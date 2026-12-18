#import "SawtAudio.h"

@implementation SawtAudio
// AVFAudio can raise NSException if the route changes during setup. Keep
// exception handling entirely in Objective-C so it never unwinds Swift frames.
+ (BOOL)startEngine:(AVAudioEngine *)engine
              input:(AVAudioNode *)input
         bufferSize:(AVAudioFrameCount)size
                tap:(AVAudioNodeTapBlock)tap
              error:(NSError **)error {
    @try {
        // Let the node negotiate its live format, even if the device just changed.
        [input installTapOnBus:0 bufferSize:size format:nil block:tap];
        [engine prepare];
        if ([engine startAndReturnError:error]) return YES;
    } @catch (NSException *exception) {
        NSLog(@"Sawt microphone startup failed: %@", exception.reason);
        if (error) {
            *error = [NSError errorWithDomain:@"SawtAudio" code:1 userInfo:@{
                NSLocalizedDescriptionKey: @"Check the microphone connection and try again."
            }];
        }
    }
    [self stopEngine:engine input:input];
    return NO;
}

+ (void)stopEngine:(AVAudioEngine *)engine input:(AVAudioNode *)input {
    @try {
        [engine stop];
        [input removeTapOnBus:0];
    } @catch (NSException *exception) {
        NSLog(@"Sawt microphone cleanup failed: %@", exception.reason);
    }
}
@end
