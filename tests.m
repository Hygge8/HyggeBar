#import <Cocoa/Cocoa.h>
#import "Lyrics.h"
#import "Spectrum.h"
int main(int argc,char **argv){@autoreleasepool{
    NSArray *r=parseLRC(@"[ti:T]\n[ar:A]\n[offset:250]\n[00:01.50][00:02]Test",@"T",@"A",10);
    assert(r.count==2 && [r[0][0] doubleValue]==1.25 && [r[1][0] doubleValue]==1.75);
    assert(!parseLRC(@"[ti:X]\n[00:01]Test",@"T",@"A",10).count);
    assert(!parseLRC(@"[ar:X]\n[00:01]Test",@"T",@"A",10).count);
    assert(!parseLRC(@"[length:200]\n[00:01]Test",@"T",@"A",10).count);
    float x[4800];
    for(int i=0;i<4800;i++)x[i]=0.05*sin(2*M_PI*640*i/48000);
    analyze(x,4800,48000);
    assert(bands[3]>0.4 && bands[2]<0.05);
    for(int i=1;i<argc;i++){
        NSString *s=[NSString stringWithContentsOfFile:@(argv[i]) encoding:NSUTF8StringEncoding error:nil];
        assert(s.length);
        printf("file %d: %lu rows\n",i,parseLRC(s,@"我不难过",@"李荣浩",298.15).count);
    }
    puts("Tests passed");
}}
