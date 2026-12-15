/* SoC_V2 simulation target for I-ADD-01. RAM[0..35] holds the signature. */
#define RV_COMPLIANCE_RV32M
#define RV_COMPLIANCE_CODE_BEGIN .section .text.init,"ax"; .globl _start; _start:
#define RV_COMPLIANCE_HALT li t0,0x10007ffc; li t1,1; sw t1,0(t0); 1: j 1b
#define RV_COMPLIANCE_CODE_END
#define RV_COMPLIANCE_DATA_BEGIN .section .signature,"aw"; .balign 16; begin_signature:
#define RV_COMPLIANCE_DATA_END .balign 16,0; end_signature:
