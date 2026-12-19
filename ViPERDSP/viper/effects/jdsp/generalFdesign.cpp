#include "jdsp_header.h"
#include <stdint.h>
#include <math.h>

void LLsinHalfTbl(double *dst, uint32_t n)
{
	const double twopi_over_n = 6.283185307179586476925286766559 / n;
	for (uint32_t i = 0; i < n; ++i)
		dst[i] = sin(twopi_over_n * i);
}
uint32_t LLIntegerLog2(uint32_t v)
{
	uint32_t i = 0;
	while (v > 1)
	{
		++i;
		v >>= 1;
	}
	return i;
}
unsigned LLRevBits(uint32_t x, uint32_t bits)
{
	uint32_t y = 0;
	while (bits--)
	{
		y = (y + y) + (x & 1);
		x >>= 1;
	}
	return y;
}
void LLbitReversalTbl(unsigned *dst, uint32_t n)
{
	uint32_t bits = LLIntegerLog2(n);
	for (uint32_t i = 0; i < n; ++i)
		dst[i] = LLRevBits(i, bits);
}

void fhtsinHalfTblFloat(float *dst, unsigned int n)
{
	const double twopi_over_n = 6.283185307179586476925286766559 / n;
	for (unsigned int i = 0; i < n; ++i)
		dst[i] = (float)sin(twopi_over_n * i);
}