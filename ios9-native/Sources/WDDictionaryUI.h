#import <UIKit/UIKit.h>

// Ordered matches for this lookup only; filenames can be longer than the card.
@interface WDDictionaryTabs : UIScrollView
- (void)displayEntries:(NSArray<NSDictionary *> *)entries target:(id)target action:(SEL)action;
- (void)selectTabAtIndex:(NSUInteger)index;
@end

// Inert native text. Only detail_text can contain markup; JSON and plain
// fallbacks stay literal. Nil means no visible definition in this fragment.
NSAttributedString *WDStyledDefinition(NSString *text, BOOL markup, UIColor *ink, UIColor *accent);
NSAttributedString *WDStyledDefinitionWithFontSize(NSString *text, BOOL markup, CGFloat fontSize, UIColor *ink, UIColor *accent);
