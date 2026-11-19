#include <stdio.h>
int main(void){int w=1600,h=1200;long count=0;for(int py=0;py<h;py++)for(int px=0;px<w;px++){double cx=(double)px/w*3.5-2.5,cy=(double)py/h*2.0-1.0,zx=0,zy=0;int k=0;while(k<200&&zx*zx+zy*zy<4.0){double t=zx*zx-zy*zy+cx;zy=2.0*zx*zy+cy;zx=t;k++;}if(k==200)count++;}printf("%ld\n",count);return 0;}
