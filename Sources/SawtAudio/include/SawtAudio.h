#import <AVFoundation/AVFoundation.h>

NS_ASSUME_NONNULL_BEGIN
@interface SawtAudio : NSObject
+ (BOOL)startEngine:(AVAudioEngine *)engine
              input:(AVAudioNode *)input
         bufferSize:(AVAudioFrameCount)size
                tap:(AVAudioNodeTapBlock)tap
              error:(NSError **)error;
+ (void)stopEngine:(AVAudioEngine *)engine input:(AVAudioNode *)input;
@end
NS_ASSUME_NONNULL_END
