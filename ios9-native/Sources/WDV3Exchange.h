#import <Foundation/Foundation.h>
NS_ASSUME_NONNULL_BEGIN
NSDictionary * _Nullable WDV3Parse(NSData *data, NSError **error);
NSDictionary * _Nullable WDV3Validate(id document, NSError **error);
NSDictionary * _Nullable WDV3Plan(NSDictionary *local, NSDictionary *incoming, NSError **error);
NSDictionary *WDV3Empty(void);
NSString *WDV3Key(NSString *table);
NSArray<NSString *> *WDV3Tables(void);
NSComparisonResult WDV3EventOrder(NSDictionary *a, NSDictionary *b);
NS_ASSUME_NONNULL_END
