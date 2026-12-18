// LKCallStateMachine implementation: Objective-C++ over herald::applyEvent
// (include/herald/call_state_machine.hpp, submodule tag v0.1.0). Total
// conversions only; no C++ exception ever escapes this file.

#import "LKCallStateMachine.h"

#include <string>
#include <vector>

#include <herald/call_state_machine.hpp>

@interface LKCallState ()
@property(nonatomic, readwrite) LKCallStateKind kind;
@property(nonatomic, copy, readwrite) NSString *callId;
@property(nonatomic, copy, readwrite) NSString *peer;
@property(nonatomic, readwrite) BOOL video;
@property(nonatomic, readwrite) LKEndReason endReason;
@end

@interface LKCallEvent ()
@property(nonatomic, readwrite) LKCallEventKind kind;
@property(nonatomic, copy, readwrite) NSString *callId;
@property(nonatomic, copy, readwrite) NSString *peer;
@property(nonatomic, readwrite) BOOL video;
@end

@interface LKEffect ()
@property(nonatomic, readwrite) LKEffectKind kind;
@property(nonatomic, copy, readwrite) NSString *messageType;
@property(nonatomic, readwrite) NSInteger timeoutMs;
@property(nonatomic, readwrite) LKEndReason reason;
- (instancetype)initWithCoreEffect:(const herald::Effect &)effect;
@end

// The core only produces valid UTF-8, so this conversion is total; on the
// impossible path it yields an empty string instead of nil to honor the
// nonnull properties.
static NSString *NSStringFromStdString(const std::string &value) {
  NSString *converted = [[NSString alloc] initWithBytes:value.data()
                                                 length:value.size()
                                               encoding:NSUTF8StringEncoding];
  return converted ?: @"";
}

static std::string StdStringFromNSString(NSString *value) {
  const char *bytes = value.UTF8String;
  return bytes != nullptr ? std::string(bytes) : std::string();
}

static LKCallStateKind LKCallStateKindFromCore(herald::CallStateKind kind) {
  switch (kind) {
  case herald::CallStateKind::Idle:
    return LKCallStateKindIdle;
  case herald::CallStateKind::OutgoingRinging:
    return LKCallStateKindOutgoingRinging;
  case herald::CallStateKind::IncomingRinging:
    return LKCallStateKindIncomingRinging;
  case herald::CallStateKind::Connecting:
    return LKCallStateKindConnecting;
  case herald::CallStateKind::Active:
    return LKCallStateKindActive;
  case herald::CallStateKind::Reconnecting:
    return LKCallStateKindReconnecting;
  case herald::CallStateKind::Ended:
    return LKCallStateKindEnded;
  }
  return LKCallStateKindIdle;
}

static herald::CallStateKind CoreCallStateKindFromWrapper(LKCallStateKind kind) {
  switch (kind) {
  case LKCallStateKindIdle:
    return herald::CallStateKind::Idle;
  case LKCallStateKindOutgoingRinging:
    return herald::CallStateKind::OutgoingRinging;
  case LKCallStateKindIncomingRinging:
    return herald::CallStateKind::IncomingRinging;
  case LKCallStateKindConnecting:
    return herald::CallStateKind::Connecting;
  case LKCallStateKindActive:
    return herald::CallStateKind::Active;
  case LKCallStateKindReconnecting:
    return herald::CallStateKind::Reconnecting;
  case LKCallStateKindEnded:
    return herald::CallStateKind::Ended;
  }
  return herald::CallStateKind::Idle;
}

static LKEndReason LKEndReasonFromCore(herald::EndReason reason) {
  switch (reason) {
  case herald::EndReason::Normal:
    return LKEndReasonNormal;
  case herald::EndReason::Busy:
    return LKEndReasonBusy;
  case herald::EndReason::Rejected:
    return LKEndReasonRejected;
  case herald::EndReason::Cancelled:
    return LKEndReasonCancelled;
  case herald::EndReason::Missed:
    return LKEndReasonMissed;
  case herald::EndReason::Timeout:
    return LKEndReasonTimeout;
  case herald::EndReason::Error:
    return LKEndReasonError;
  }
  return LKEndReasonNormal;
}

static herald::EndReason CoreEndReasonFromWrapper(LKEndReason reason) {
  switch (reason) {
  case LKEndReasonNormal:
    return herald::EndReason::Normal;
  case LKEndReasonBusy:
    return herald::EndReason::Busy;
  case LKEndReasonRejected:
    return herald::EndReason::Rejected;
  case LKEndReasonCancelled:
    return herald::EndReason::Cancelled;
  case LKEndReasonMissed:
    return herald::EndReason::Missed;
  case LKEndReasonTimeout:
    return herald::EndReason::Timeout;
  case LKEndReasonError:
    return herald::EndReason::Error;
  }
  return herald::EndReason::Normal;
}

static herald::CallEvent::Kind CoreCallEventKindFromWrapper(
    LKCallEventKind kind) {
  switch (kind) {
  case LKCallEventKindLocalInvite:
    return herald::CallEvent::LocalInvite;
  case LKCallEventKindLocalAccept:
    return herald::CallEvent::LocalAccept;
  case LKCallEventKindLocalReject:
    return herald::CallEvent::LocalReject;
  case LKCallEventKindLocalCancel:
    return herald::CallEvent::LocalCancel;
  case LKCallEventKindLocalHangup:
    return herald::CallEvent::LocalHangup;
  case LKCallEventKindRemoteInvite:
    return herald::CallEvent::RemoteInvite;
  case LKCallEventKindRemoteRinging:
    return herald::CallEvent::RemoteRinging;
  case LKCallEventKindRemoteAccept:
    return herald::CallEvent::RemoteAccept;
  case LKCallEventKindRemoteReject:
    return herald::CallEvent::RemoteReject;
  case LKCallEventKindRemoteBusy:
    return herald::CallEvent::RemoteBusy;
  case LKCallEventKindRemoteCancel:
    return herald::CallEvent::RemoteCancel;
  case LKCallEventKindRemoteOffer:
    return herald::CallEvent::RemoteOffer;
  case LKCallEventKindRemoteAnswer:
    return herald::CallEvent::RemoteAnswer;
  case LKCallEventKindRemoteIce:
    return herald::CallEvent::RemoteIce;
  case LKCallEventKindRemoteIceRestart:
    return herald::CallEvent::RemoteIceRestart;
  case LKCallEventKindRemoteHangup:
    return herald::CallEvent::RemoteHangup;
  case LKCallEventKindIceConnected:
    return herald::CallEvent::IceConnected;
  case LKCallEventKindIceFailed:
    return herald::CallEvent::IceFailed;
  case LKCallEventKindNetworkChanged:
    return herald::CallEvent::NetworkChanged;
  case LKCallEventKindTimerRingExpired:
    return herald::CallEvent::TimerRingExpired;
  case LKCallEventKindTimerConnectExpired:
    return herald::CallEvent::TimerConnectExpired;
  case LKCallEventKindTimerReconnectExpired:
    return herald::CallEvent::TimerReconnectExpired;
  }
  return herald::CallEvent::LocalInvite;
}

static herald::CallState CoreCallStateFromWrapper(LKCallState *state) {
  herald::CallState core;
  core.kind = CoreCallStateKindFromWrapper(state.kind);
  core.callId = StdStringFromNSString(state.callId);
  core.peer = StdStringFromNSString(state.peer);
  core.video = state.video ? true : false;
  core.reason = CoreEndReasonFromWrapper(state.endReason);
  return core;
}

static LKCallState *LKCallStateFromCore(const herald::CallState &state) {
  return [[LKCallState alloc]
      initWithKind:LKCallStateKindFromCore(state.kind)
             callId:NSStringFromStdString(state.callId)
               peer:NSStringFromStdString(state.peer)
              video:state.video ? YES : NO
          endReason:LKEndReasonFromCore(state.reason)];
}

@implementation LKCallState

- (instancetype)initWithKind:(LKCallStateKind)kind
                      callId:(NSString *)callId
                        peer:(NSString *)peer
                       video:(BOOL)video
                   endReason:(LKEndReason)endReason {
  if ((self = [super init])) {
    _kind = kind;
    _callId = callId;
    _peer = peer;
    _video = video;
    _endReason = endReason;
  }
  return self;
}

+ (LKCallState *)idle {
  return [[LKCallState alloc] initWithKind:LKCallStateKindIdle
                                     callId:@""
                                       peer:@""
                                      video:NO
                                  endReason:LKEndReasonNormal];
}

@end

@implementation LKCallEvent

- (instancetype)initWithKind:(LKCallEventKind)kind
                      callId:(NSString *)callId
                        peer:(NSString *)peer
                       video:(BOOL)video {
  if ((self = [super init])) {
    _kind = kind;
    _callId = callId;
    _peer = peer;
    _video = video;
  }
  return self;
}

@end

@implementation LKEffect

- (instancetype)initWithCoreEffect:(const herald::Effect &)effect {
  if ((self = [super init])) {
    _kind = static_cast<LKEffectKind>(effect.kind);
    _messageType = NSStringFromStdString(effect.messageType);
    _timeoutMs = effect.timeoutMs;
    _reason = LKEndReasonFromCore(effect.reason);
  }
  return self;
}

@end

@implementation LKCallStateMachine {
  herald::CallState _coreState;
}

- (instancetype)initWithState:(LKCallState *)state {
  if ((self = [super init])) {
    _coreState = CoreCallStateFromWrapper(state);
  }
  return self;
}

- (LKCallState *)state {
  return LKCallStateFromCore(_coreState);
}

- (NSArray<LKEffect *> *)applyWithEvent:(LKCallEvent *)event {
  herald::CallEvent coreEvent;
  coreEvent.kind = CoreCallEventKindFromWrapper(event.kind);
  coreEvent.callId = StdStringFromNSString(event.callId);
  coreEvent.peer = StdStringFromNSString(event.peer);
  coreEvent.video = event.video ? true : false;

  const herald::Transition transition =
      herald::applyEvent(_coreState, coreEvent);
  _coreState = transition.next;

  NSMutableArray<LKEffect *> *effects =
      [NSMutableArray arrayWithCapacity:transition.effects.size()];
  for (const herald::Effect &effect : transition.effects) {
    [effects addObject:[[LKEffect alloc] initWithCoreEffect:effect]];
  }
  return [effects copy];
}

@end
