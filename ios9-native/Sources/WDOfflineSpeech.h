#import <UIKit/UIKit.h>

// Main thread only. Both surfaces share one player; switching utterances
// interrupts instead of queuing. Playback never opens the learning database.
@interface WDOfflineSpeech : UIStackView
+ (instancetype)controlsForWord:(NSString *)word sentence:(NSString *)sentence;
- (void)setWord:(NSString *)word sentence:(NSString *)sentence;
- (void)identifyVocabularyRow:(NSInteger)row;
+ (void)stop;
@end
