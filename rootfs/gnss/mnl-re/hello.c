/* hello.c - round 85 step 1: prove AArch32 (armhf) ELF execution on mainline arm64 */
#include <stdio.h>
#include <unistd.h>

int main(void)
{
	printf("RESULT=HELLO-OK pid=%d ptr=%p\n", (int)getpid(), (void *)main);
	return 0;
}
