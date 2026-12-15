"""本项目CRC32帧协议下载器：BEGIN/DATA/END停等重传，RUN只发送一次。"""
from __future__ import annotations

import argparse
import json
from pathlib import Path
import struct
import sys
import time
import zlib

import serial
from serial.tools import list_ports


def encode_frame(opcode: int, seq: int, offset: int, payload: bytes = b'') -> bytes:
    body = struct.pack('<BBHIHH', 1, opcode, seq, offset, len(payload), 0) + payload
    raw = body + struct.pack('<I', zlib.crc32(body))
    result = bytearray([0x7E])
    for value in raw:
        result.extend([0x7D, value ^ 0x20] if value in (0x7E, 0x7D) else [value])
    result.append(0x7E)
    return bytes(result)


def decode_content(raw: bytes) -> tuple[int, int, int, bytes]:
    if len(raw) < 16 or zlib.crc32(raw[:-4]) != struct.unpack('<I', raw[-4:])[0]:
        raise ValueError('reply frame CRC/length error')
    version, opcode, seq, offset, length, reserved = struct.unpack('<BBHIHH', raw[:12])
    if version != 1 or reserved != 0 or length != len(raw) - 16:
        raise ValueError('reply frame header error')
    return opcode, seq, offset, raw[12:-4]


class FrameReader:
    def __init__(self, port: serial.Serial):
        self.port = port
        self.content = bytearray()
        self.escaped = False
        self.in_frame = False
        self.capture = bytearray()

    def read_reply(self, seq: int, offset: int, state: int, timeout: float) -> None:
        deadline = time.monotonic() + timeout
        while time.monotonic() < deadline:
            data = self.port.read(1)
            if not data:
                continue
            self.capture.extend(data)
            value = data[0]
            if value == 0x7E:
                raw = bytes(self.content)
                incomplete_escape = self.escaped
                self.content.clear()
                self.escaped = False
                self.in_frame = True
                if not raw or incomplete_escape:
                    continue
                try:
                    opcode, reply_seq, reply_offset, payload = decode_content(raw)
                except ValueError:
                    continue
                if reply_seq != seq:
                    continue
                if opcode not in (0x80, 0x81) or len(payload) != 4 or payload[2:] != b'\0\0':
                    raise RuntimeError('invalid ACK/NACK content')
                if opcode == 0x81:
                    raise RuntimeError(f'NACK seq={seq} code={payload[0]} state={payload[1]} offset={reply_offset}')
                if reply_offset != offset or payload[:2] != bytes([0, state]):
                    raise RuntimeError(f'ACK mismatch seq={seq} offset={reply_offset} state={payload[1]}')
                return
            if not self.in_frame:
                continue
            if self.escaped:
                self.content.append(value ^ 0x20)
                self.escaped = False
            elif value == 0x7D:
                self.escaped = True
            else:
                self.content.append(value)
            if len(self.content) > 272:
                self.content.clear()
                self.escaped = False
                self.in_frame = False
        raise TimeoutError(f'ACK timeout seq={seq}; check RESET, J12 and UART RX/TX')


def exchange(port: serial.Serial, reader: FrameReader, opcode: int, seq: int, offset: int,
             payload: bytes, expected_offset: int, expected_state: int, timeout: float, attempts: int) -> None:
    wire = encode_frame(opcode, seq, offset, payload)
    for attempt in range(attempts):
        port.write(wire)
        port.flush()
        try:
            reader.read_reply(seq, expected_offset, expected_state, timeout)
            return
        except TimeoutError:
            if attempt + 1 == attempts:
                raise
            print(f'Retry seq={seq} attempt={attempt+2}', flush=True)


def available_ports() -> list:
    return list(list_ports.comports())


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('binary', type=Path, nargs='?')
    parser.add_argument('--port')
    parser.add_argument('--list', action='store_true')
    parser.add_argument('--timeout', type=float, default=2.0)
    parser.add_argument('--monitor-seconds', type=float, default=0.0, help='0: monitor until Ctrl+C')
    parser.add_argument('--expect', default='hello world')
    parser.add_argument('--expect-lines', type=int, default=1)
    parser.add_argument('--log', type=Path)
    args = parser.parse_args()
    ports = available_ports()
    if args.list:
        for p in ports:
            print(p.device, p.description, p.hwid)
        return 0
    if args.binary is None:
        parser.error('binary is required unless --list is used')
    if args.timeout <= 0 or args.monitor_seconds < 0 or args.expect_lines < 1:
        parser.error('invalid timeout/monitor/expected line count')
    if not args.port:
        candidates = [p.device for p in ports if p.vid == 0x1A86 and p.pid == 0x7523]
        if len(candidates) != 1:
            parser.error('specify --port; exactly one CH340 was not detected')
        args.port = candidates[0]
    image = args.binary.read_bytes()
    if not 4 <= len(image) <= 65536:
        parser.error('binary must contain 4..65536 bytes')
    image += b'\0' * (-len(image) % 4)
    image_crc = zlib.crc32(image)
    print(f'Download {len(image)} bytes CRC={image_crc:08X} port={args.port} baud=115200', flush=True)
    output = bytearray()
    run_ack = False
    port = serial.Serial(port=None, baudrate=115200, timeout=0.05, write_timeout=2.0)
    port.dtr = False
    port.rts = False
    port.port = args.port
    port.open()
    with port:
        # 只在会话开始清残留，发送命令后绝不清输入，以免丢ACK或应用横幅。
        port.reset_input_buffer()
        reader = FrameReader(port)
        exchange(port, reader, 1, 0, 0, struct.pack('<III', len(image), 0, image_crc), 0, 1, args.timeout, 3)
        seq = 1
        for offset in range(0, len(image), 256):
            chunk = image[offset:offset+256]
            exchange(port, reader, 2, seq, offset, chunk, offset+len(chunk), 1, args.timeout, 3)
            seq += 1
        exchange(port, reader, 3, seq, len(image), b'', len(image), 3, args.timeout, 3)
        print('VERIFIED: actual ROM readback CRC matched', flush=True)
        seq += 1
        reader.capture.clear()
        try:
            # RUN跨拥有者边界，只发送一次；不向已经运行的应用盲目重传协议帧。
            exchange(port, reader, 4, seq, 0, b'', len(image), 4, args.timeout, 1)
            run_ack = True
            print('RUN ACK: ARMED', flush=True)
        except TimeoutError:
            output.extend(reader.capture)
            print('RUN ACK not confirmed; observing application without retransmitting RUN', flush=True)
        start = time.monotonic()
        try:
            while args.monitor_seconds == 0 or time.monotonic() - start < args.monitor_seconds:
                data = port.read(1024)
                if data:
                    output.extend(data)
                    sys.stdout.buffer.write(data)
                    sys.stdout.buffer.flush()
        except KeyboardInterrupt:
            pass
    count = bytes(output).count(args.expect.encode())
    result = dict(port=args.port, image_bytes=len(image), image_crc=f'{image_crc:08X}',
                  verified=True, run_ack=run_ack, expected_text=args.expect, occurrences=count,
                  passed=count >= args.expect_lines, application_text=output.decode('utf-8', errors='replace'))
    if args.log:
        args.log.parent.mkdir(parents=True, exist_ok=True)
        args.log.write_text(json.dumps(result, ensure_ascii=False, indent=2), encoding='utf-8')
    print(f'\nAPPLICATION {"PASS" if result["passed"] else "FAIL"}: {count} occurrences', flush=True)
    return 0 if result['passed'] else 2


if __name__ == '__main__':
    try:
        raise SystemExit(main())
    except (OSError, RuntimeError, TimeoutError, serial.SerialException) as exc:
        print(f'DOWNLOAD FAILED: {exc}', file=sys.stderr)
        raise SystemExit(1)
