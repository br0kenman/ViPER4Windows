#ifndef _EEL_JDSP_HD_H_
#define _EEL_JDSP_HD_H_
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif
extern void LLbitReversalTbl(unsigned *dst, uint32_t n);
extern void fhtsinHalfTblFloat(float *dst, unsigned int n);
extern void LLdiscreteHartleyFloat(float *A, const int nPoints, const float *sinTab);
extern void writeCircularStringBuf(char *cmdCur);
#ifdef __cplusplus
}
#endif

#ifndef EEL_STRING_STDOUT_WRITE
#define EEL_STRING_STDOUT_WRITE(msg, len) do { writeCircularStringBuf((char *)(msg)); } while(0)
#endif
#endif
