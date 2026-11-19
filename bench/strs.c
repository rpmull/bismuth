#include <stdio.h>
#include <stdlib.h>
#include <string.h>
int main(void){long total=0;size_t cap=1<<20,len=0;char*b=malloc(cap);char s[32];for(long i=0;i<2000000;i++){int l=snprintf(s,32,"item-%ld",i);total+=l;if(s[l-1]=='7'){if(len+l+1>cap){cap*=2;b=realloc(b,cap);}memcpy(b+len,s,l);len+=l;b[len++]=',';}}
long parts=0,h=0,st=0;for(size_t i=0;i<=len;i++){if(i==len||b[i]==','){parts++;h+=i-st;st=i+1;}}printf("%ld %ld %ld\n",total,parts,h);return 0;}
