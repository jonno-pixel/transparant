#import <Foundation/Foundation.h>

@interface LocalLibrary : NSObject
- (instancetype)initWithDirectory:(NSURL *)directory;
- (NSDictionary *)modelRecord;
- (NSArray<NSURL *> *)locationsForModel:(NSDictionary *)record;
- (NSDictionary *)importModel:(NSArray<NSURL *> *)chosen error:(NSError **)error;
- (BOOL)removeModel:(NSError **)error;
- (NSArray<NSDictionary *> *)readMessages;
- (BOOL)writeMessages:(NSArray<NSDictionary *> *)messages error:(NSError **)error;
@end
