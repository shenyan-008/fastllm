#include "fastllm.h"
#include <cstdio>
#include <sys/wait.h>
#include <unistd.h>
using namespace fastllm;
int main(){
 Data original(FLOAT32,{1,3},{5,7,9}); Data alias; alias=original;
 bool shallow=alias.cpuData==original.cpuData; alias.isFake=true;
 printf("Data implicit operator= shares allocation: %s\n", shallow?"YES":"NO");
 return shallow?0:1;
}