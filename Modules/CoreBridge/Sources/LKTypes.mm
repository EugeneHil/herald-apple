// LKTypes implementation: every getter reads the matching kType* constant
// from include/herald/messages.hpp (submodule tag v0.1.0). A class-property
// interface needs an implementation translation unit, so this file exists
// next to the plan's LKTypes.h.

#import "LKTypes.h"

#include <string_view>

#include <herald/envelope.hpp>
#include <herald/messages.hpp>

// The core only produces valid UTF-8, so this conversion is total; on the
// impossible path it yields an empty string instead of nil to honor the
// nonnull properties.
static NSString *NSStringFromStdString(std::string_view value) {
  NSString *converted = [[NSString alloc] initWithBytes:value.data()
                                                 length:value.size()
                                               encoding:NSUTF8StringEncoding];
  return converted ?: @"";
}

#define LK_TYPE_GETTER(property, constant)      \
  + (NSString *)property {                      \
    return NSStringFromStdString(constant);     \
  }

@implementation LKTypes

LK_TYPE_GETTER(sessionHello, herald::kTypeSessionHello)
LK_TYPE_GETTER(sessionPing, herald::kTypeSessionPing)
LK_TYPE_GETTER(sessionPong, herald::kTypeSessionPong)
LK_TYPE_GETTER(sessionError, herald::kTypeSessionError)
LK_TYPE_GETTER(presenceChanged, herald::kTypePresenceChanged)
LK_TYPE_GETTER(callInvite, herald::kTypeCallInvite)
LK_TYPE_GETTER(callRinging, herald::kTypeCallRinging)
LK_TYPE_GETTER(callAccept, herald::kTypeCallAccept)
LK_TYPE_GETTER(callReject, herald::kTypeCallReject)
LK_TYPE_GETTER(callBusy, herald::kTypeCallBusy)
LK_TYPE_GETTER(callCancel, herald::kTypeCallCancel)
LK_TYPE_GETTER(callOffer, herald::kTypeCallOffer)
LK_TYPE_GETTER(callAnswer, herald::kTypeCallAnswer)
LK_TYPE_GETTER(callIce, herald::kTypeCallIce)
LK_TYPE_GETTER(callIceRestart, herald::kTypeCallIceRestart)
LK_TYPE_GETTER(callHangup, herald::kTypeCallHangup)
LK_TYPE_GETTER(msgSend, herald::kTypeMsgSend)
LK_TYPE_GETTER(msgStored, herald::kTypeMsgStored)
LK_TYPE_GETTER(msgDeliver, herald::kTypeMsgDeliver)
LK_TYPE_GETTER(msgAckDelivered, herald::kTypeMsgAckDelivered)
LK_TYPE_GETTER(msgAckRead, herald::kTypeMsgAckRead)
LK_TYPE_GETTER(msgSync, herald::kTypeMsgSync)
LK_TYPE_GETTER(fileOffer, herald::kTypeFileOffer)
LK_TYPE_GETTER(fileAccept, herald::kTypeFileAccept)
LK_TYPE_GETTER(fileCancel, herald::kTypeFileCancel)

+ (NSUInteger)maxEnvelopeBytes {
  return herald::kMaxEnvelopeBytes;
}

@end
