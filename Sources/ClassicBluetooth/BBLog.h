// The one helper AvrcpController.m needs from Blue Bloom's BBLog.
#import <Foundation/Foundation.h>

static inline NSString *BBHex(const uint8_t *bytes, size_t length) {
    NSMutableString *text = [NSMutableString string];
    for (size_t i = 0; i < length; i++) [text appendFormat:i ? @" %02X" : @"%02X", bytes[i]];
    return text;
}
