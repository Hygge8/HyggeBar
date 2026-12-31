#import <Foundation/Foundation.h>

static NSArray *parseLRC(NSString *text, NSString *title, NSString *artist, double duration) {
    NSMutableArray *rows = [NSMutableArray array];
    double offset = 0;
    NSRegularExpression *time = [NSRegularExpression regularExpressionWithPattern:@"^\\[(\\d+):(\\d+(?:\\.\\d+)?)\\]" options:0 error:nil];
    for (NSString *raw in [text componentsSeparatedByCharactersInSet:NSCharacterSet.newlineCharacterSet]) {
        NSString *line = [raw stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
        if ([line hasSuffix:@"]"]) {
            NSRange colon = [line rangeOfString:@":"];
            if (colon.location != NSNotFound) {
                NSString *key = [line substringToIndex:colon.location].lowercaseString;
                NSString *value = [[line substringWithRange:NSMakeRange(colon.location+1,line.length-colon.location-2)] stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
                if ([key isEqual:@"[ti"] && [title caseInsensitiveCompare:value]) return @[];
                if ([key isEqual:@"[ar"] && [artist caseInsensitiveCompare:value]) return @[];
                if ([key isEqual:@"[offset"]) offset = value.doubleValue/1000;
                if ([key isEqual:@"[length"] && duration>0) {
                    NSArray *parts = [value componentsSeparatedByString:@":"];
                    double seconds = [parts.lastObject doubleValue] + (parts.count==2 ? 60*[parts.firstObject doubleValue] : 0);
                    if (seconds>0 && fabs(seconds-duration)>5) return @[];
                }
            }
        }
        NSMutableArray *times = [NSMutableArray array];
        NSTextCheckingResult *m;
        while ((m=[time firstMatchInString:line options:0 range:NSMakeRange(0,line.length)])) {
            [times addObject:@([[line substringWithRange:[m rangeAtIndex:1]] doubleValue]*60+[[line substringWithRange:[m rangeAtIndex:2]] doubleValue])];
            line=[line substringFromIndex:NSMaxRange(m.range)];
        }
        line=[[line componentsSeparatedByString:@"[tr:"] firstObject];
        line=[line stringByReplacingOccurrencesOfString:@"<\\d+:\\d+(?:\\.\\d+)?>" withString:@"" options:NSRegularExpressionSearch range:NSMakeRange(0,line.length)];
        for (NSNumber *t in times) [rows addObject:@[t,line]];
    }
    NSMutableArray *result=[NSMutableArray array];
    for (NSArray *r in rows) [result addObject:@[@([r[0] doubleValue]-offset),r[1]]];
    return [result sortedArrayUsingComparator:^NSComparisonResult(NSArray *a,NSArray *b){return [a[0] compare:b[0]];}];
}
