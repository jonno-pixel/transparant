#import "LocalLibrary.h"
#include "Conversation.hpp"

static NSError *FileIssue(NSString *description) {
    return [NSError errorWithDomain:@"Turnline.LocalLibrary" code:1 userInfo:@{NSLocalizedDescriptionKey: description}];
}

static NSArray<NSURL *> *VerifiedOrder(NSArray<NSURL *> *chosen, NSError **error) {
    NSArray<NSURL *> *files = [chosen sortedArrayUsingComparator:^NSComparisonResult(NSURL *lhs, NSURL *rhs) {
        return [lhs.lastPathComponent compare:rhs.lastPathComponent options:NSLiteralSearch];
    }];
    if (!files.count) { *error = FileIssue(@"Select a GGUF file."); return nil; }
    for (NSURL *file in files) {
        if (![file.pathExtension isEqualToString:@"gguf"]) { *error = FileIssue(@"Select a .gguf file."); return nil; }
    }
    NSString *first = files.firstObject.lastPathComponent;
    NSRange suffix = [first rangeOfString:@"-[0-9]{5}-of-[0-9]{5}\\.gguf$" options:NSRegularExpressionSearch];
    if (files.count == 1 && suffix.location == NSNotFound) { return files; }
    if (suffix.location != NSNotFound) {
        NSString *prefix = [first substringToIndex:suffix.location];
        BOOL complete = YES;
        for (NSUInteger i = 0; i < files.count; ++i) {
            NSString *expected = [NSString stringWithFormat:@"%@-%05lu-of-%05lu.gguf", prefix,
                static_cast<unsigned long>(i + 1), static_cast<unsigned long>(files.count)];
            if (![files[i].lastPathComponent isEqualToString:expected]) { complete = NO; break; }
        }
        if (complete) { return files; }
    }
    *error = FileIssue(@"Select every part of one split GGUF in the same import.");
    return nil;
}

static BOOL SaveUserFile(NSURL *inputURL, NSURL *outputURL, uint64_t &budget, NSError **error) {
    BOOL scoped = [inputURL startAccessingSecurityScopedResource];
    @try {
        NSDictionary *metadata = [inputURL resourceValuesForKeys:@[NSURLFileSizeKey, NSURLIsRegularFileKey] error:error];
        if (!metadata) { return NO; }
        uint64_t length = [metadata[NSURLFileSizeKey] unsignedLongLongValue];
        if (![metadata[NSURLIsRegularFileKey] boolValue] || length < 4) {
            *error = FileIssue(@"This file is not a readable GGUF.");
            return NO;
        }
        if (length > budget) { *error = FileIssue(@"The combined model files exceed 3.60 GB."); return NO; }
        NSFileHandle *input = [NSFileHandle fileHandleForReadingFromURL:inputURL error:error];
        if (!input) { return NO; }
        NSData *magic = [input readDataUpToLength:4 error:error];
        if (!magic) { return NO; }
        if (![magic isEqualToData:[NSData dataWithBytes:"GGUF" length:4]]) {
            *error = FileIssue(@"This file has no GGUF header.");
            return NO;
        }
        if (![magic writeToURL:outputURL options:0 error:error]) { return NO; }
        NSFileHandle *output = [NSFileHandle fileHandleForWritingToURL:outputURL error:error];
        if (!output || ![output seekToEndReturningOffset:nullptr error:error]) { return NO; }
        uint64_t written = 4;
        while (true) {
            @autoreleasepool {
                NSData *part = [input readDataUpToLength:1024 * 1024 error:error];
                if (!part) { return NO; }
                if (part.length == 0) { break; }
                if (part.length > length - written) {
                    *error = FileIssue(@"The file changed size during import.");
                    return NO;
                }
                if (![output writeData:part error:error]) { return NO; }
                written += part.length;
            }
        }
        if (written != length) { *error = FileIssue(@"The file changed size during import."); return NO; }
        if (![output synchronizeAndReturnError:error] || ![output closeAndReturnError:error]) { return NO; }
        budget -= written;
        return YES;
    } @finally {
        if (scoped) { [inputURL stopAccessingSecurityScopedResource]; }
    }
}

@implementation LocalLibrary {
    NSURL *_directory;
    NSURL *_model;
    NSURL *_messages;
}

- (instancetype)initWithDirectory:(NSURL *)directory {
    if ((self = [super init])) {
        _directory = directory;
        _model = [directory URLByAppendingPathComponent:@"Model" isDirectory:YES];
        _messages = [directory URLByAppendingPathComponent:@"Messages.plist"];
    }
    return self;
}

- (NSDictionary *)modelRecord {
    NSDictionary *record = [NSDictionary dictionaryWithContentsOfURL:[_model URLByAppendingPathComponent:@"Record.plist"]];
    if (![record[@"id"] isKindOfClass:NSString.class] || ![record[@"files"] isKindOfClass:NSArray.class] ||
        [record[@"files"] count] == 0) { return nil; }
    for (id name in record[@"files"]) {
        if (![name isKindOfClass:NSString.class] || [name containsString:@"/"] || ![name hasSuffix:@".gguf"]) { return nil; }
    }
    return record;
}

- (NSArray<NSURL *> *)locationsForModel:(NSDictionary *)record {
    NSMutableArray<NSURL *> *urls = [NSMutableArray array];
    for (NSString *name in record[@"files"]) { [urls addObject:[_model URLByAppendingPathComponent:name]]; }
    return urls;
}

- (NSDictionary *)importModel:(NSArray<NSURL *> *)chosen error:(NSError **)error {
    NSArray<NSURL *> *files = VerifiedOrder(chosen, error);
    if (!files) { return nil; }
    NSString *identifier = NSUUID.UUID.UUIDString;
    NSURL *stage = [_directory URLByAppendingPathComponent:[@"Imported-" stringByAppendingString:identifier] isDirectory:YES];
    NSFileManager *manager = NSFileManager.defaultManager;
    if (![manager createDirectoryAtURL:stage withIntermediateDirectories:YES attributes:nil error:error]) { return nil; }
    @try {
        uint64_t remaining = turnline::model_size_limit;
        NSMutableArray<NSString *> *names = [NSMutableArray array];
        for (NSURL *url in files) {
            NSString *name = url.lastPathComponent;
            if (!SaveUserFile(url, [stage URLByAppendingPathComponent:name], remaining, error)) { return nil; }
            [names addObject:name];
        }
        NSDictionary *record = @{@"id": identifier, @"files": names};
        if (![record writeToURL:[stage URLByAppendingPathComponent:@"Record.plist"] error:error] ||
            ![manager moveItemAtURL:stage toURL:_model error:error]) { return nil; }
        [_model setResourceValue:@YES forKey:NSURLIsExcludedFromBackupKey error:nullptr];
        return record;
    } @finally {
        if ([manager fileExistsAtPath:stage.path]) { [manager removeItemAtURL:stage error:nullptr]; }
    }
}

- (BOOL)removeModel:(NSError **)error {
    NSFileManager *manager = NSFileManager.defaultManager;
    return ![manager fileExistsAtPath:_model.path] || [manager removeItemAtURL:_model error:error];
}

- (NSArray<NSDictionary *> *)readMessages {
    NSArray *messages = [NSArray arrayWithContentsOfURL:_messages];
    NSMutableArray<NSDictionary *> *usable = [NSMutableArray array];
    for (id row in messages) {
        if (![row isKindOfClass:NSDictionary.class]) { continue; }
        if ([row[@"body"] isKindOfClass:NSData.class] && [row[@"user"] isKindOfClass:NSNumber.class] &&
            [row[@"model"] isKindOfClass:NSString.class] && [row[@"tokens"] isKindOfClass:NSArray.class]) {
            [usable addObject:row];
        }
    }
    return usable;
}

- (BOOL)writeMessages:(NSArray<NSDictionary *> *)messages error:(NSError **)error {
    NSData *archive = [NSPropertyListSerialization dataWithPropertyList:messages format:NSPropertyListBinaryFormat_v1_0
                                                               options:0 error:error];
    return archive && [archive writeToURL:_messages options:NSDataWritingAtomic error:error];
}

@end
