#import <UIKit/UIKit.h>

extern NSString * const WDSpeechRateDefaultsKey;
extern NSString * const WDSpeechAccentDefaultsKey;

// Main thread only. Both surfaces share one player; switching utterances
// interrupts instead of queuing. Playback never opens the learning database.
@interface WDOfflineSpeech : UIStackView
+ (instancetype)controlsForWord:(NSString *)word sentence:(NSString *)sentence;
- (void)setWord:(NSString *)word sentence:(NSString *)sentence;
- (void)identifyVocabularyRow:(NSInteger)row;
+ (float)preferredRate;
+ (NSString *)preferredAccent;
+ (void)stop;
@end
