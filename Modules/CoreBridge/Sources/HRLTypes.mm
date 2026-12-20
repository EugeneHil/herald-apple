// HRLTypes implementation: every getter reads the matching kType* constant
// from include/herald/messages.hpp (pinned herald-core `develop` commit). A
// class-property interface needs an implementation translation unit, so this
// file exists next to the plan's HRLTypes.h.

#import "HRLTypes.h"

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

#define HRL_TYPE_GETTER(property, constant)      \
  + (NSString *)property {                      \
    return NSStringFromStdString(constant);     \
  }

@implementation HRLTypes

HRL_TYPE_GETTER(sessionHello, herald::kTypeSessionHello)
HRL_TYPE_GETTER(sessionPing, herald::kTypeSessionPing)
HRL_TYPE_GETTER(sessionPong, herald::kTypeSessionPong)
HRL_TYPE_GETTER(sessionError, herald::kTypeSessionError)
HRL_TYPE_GETTER(presenceChanged, herald::kTypePresenceChanged)
HRL_TYPE_GETTER(callInvite, herald::kTypeCallInvite)
HRL_TYPE_GETTER(callRinging, herald::kTypeCallRinging)
HRL_TYPE_GETTER(callAccept, herald::kTypeCallAccept)
HRL_TYPE_GETTER(callReject, herald::kTypeCallReject)
HRL_TYPE_GETTER(callBusy, herald::kTypeCallBusy)
HRL_TYPE_GETTER(callCancel, herald::kTypeCallCancel)
HRL_TYPE_GETTER(callOffer, herald::kTypeCallOffer)
HRL_TYPE_GETTER(callAnswer, herald::kTypeCallAnswer)
HRL_TYPE_GETTER(callIce, herald::kTypeCallIce)
HRL_TYPE_GETTER(callIceRestart, herald::kTypeCallIceRestart)
HRL_TYPE_GETTER(callHangup, herald::kTypeCallHangup)
HRL_TYPE_GETTER(msgSend, herald::kTypeMsgSend)
HRL_TYPE_GETTER(msgStored, herald::kTypeMsgStored)
HRL_TYPE_GETTER(msgDeliver, herald::kTypeMsgDeliver)
HRL_TYPE_GETTER(msgAckDelivered, herald::kTypeMsgAckDelivered)
HRL_TYPE_GETTER(msgAckRead, herald::kTypeMsgAckRead)
HRL_TYPE_GETTER(msgSync, herald::kTypeMsgSync)
HRL_TYPE_GETTER(fileOffer, herald::kTypeFileOffer)
HRL_TYPE_GETTER(fileAccept, herald::kTypeFileAccept)
HRL_TYPE_GETTER(fileCancel, herald::kTypeFileCancel)

+ (NSUInteger)maxEnvelopeBytes {
  return herald::kMaxEnvelopeBytes;
}

@end
