#import <CoreAudio/AudioHardwareTapping.h>
#import <CoreAudio/CoreAudio.h>
#import <CoreAudio/CATapDescription.h>
#import <stdatomic.h>

// Eight Goertzel filters on the selected process's mono output.
static _Atomic(float) bands[8];
static AudioObjectID tap,device;
static AudioDeviceIOProcID proc;
static void analyze(const float *x, int n, double sampleRate) {
    if(n<16)return;
    for(int k=0;k<8;k++){
        float coeff=2*cos(2*M_PI*80*(1<<k)/sampleRate);
        float a=0,b=0;
        for(int i=0;i<n;i++){
            float next=x[i]+coeff*a-b;
            b=a;a=next;
        }
        float v=sqrtf(fmaxf(0,a*a+b*b-coeff*a*b))/n;
        bands[k]=fmaxf(bands[k]*0.89f,fminf(1,sqrtf(v*10)));
    }
}
static void stopAudio(void){
    if(proc){AudioDeviceStop(device,proc);AudioDeviceDestroyIOProcID(device,proc);proc=NULL;}
    if(device){AudioHardwareDestroyAggregateDevice(device);device=0;}
    if(tap){AudioHardwareDestroyProcessTap(tap);tap=0;}
    for(int i=0;i<8;i++)bands[i]=0;
}
static inline BOOL startAudio(pid_t pid){
    stopAudio();
    AudioObjectPropertyAddress p={kAudioHardwarePropertyTranslatePIDToProcessObject,kAudioObjectPropertyScopeGlobal,0};
    AudioObjectID obj=0;
    UInt32 size=sizeof(obj);
    if(AudioObjectGetPropertyData(kAudioObjectSystemObject,&p,sizeof(pid),&pid,&size,&obj)||!obj)return NO;
    CATapDescription *desc=[[CATapDescription alloc] initMonoMixdownOfProcesses:@[@(obj)]];
    desc.privateTap=YES;
    desc.name=@"HyggeBar";
    desc.muteBehavior=CATapUnmuted;
    if(AudioHardwareCreateProcessTap(desc,&tap))return NO;
    NSDictionary *settings=@{
        @kAudioAggregateDeviceNameKey:@"HyggeBar",
        @kAudioAggregateDeviceUIDKey:NSUUID.UUID.UUIDString,
        @kAudioAggregateDeviceIsPrivateKey:@YES,
        @kAudioAggregateDeviceTapListKey:@[@{@kAudioSubTapUIDKey:desc.UUID.UUIDString}]
    };
    AudioStreamBasicDescription fmt={0};
    size=sizeof(fmt);
    p.mSelector=kAudioTapPropertyFormat;
    if(AudioObjectGetPropertyData(tap,&p,0,NULL,&size,&fmt) || fmt.mChannelsPerFrame!=1 ||
       !(fmt.mFormatFlags & kAudioFormatFlagIsFloat) || fmt.mBitsPerChannel!=32 ||
       AudioHardwareCreateAggregateDevice((__bridge CFDictionaryRef)settings,&device) ||
       AudioDeviceCreateIOProcIDWithBlock(&proc,device,NULL,^(const AudioTimeStamp *now,const AudioBufferList *in,const AudioTimeStamp *it,AudioBufferList *out,const AudioTimeStamp *ot){
        if(in && in->mNumberBuffers && in->mBuffers[0].mData)
            analyze(in->mBuffers[0].mData,in->mBuffers[0].mDataByteSize/sizeof(float),fmt.mSampleRate);
       }) || AudioDeviceStart(device,proc)){
        stopAudio();return NO;
    }
    return YES;
}
