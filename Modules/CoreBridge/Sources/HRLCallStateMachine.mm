// HRLCallStateMachine implementation: Objective-C++ over herald::applyEvent
// (include/herald/call_state_machine.hpp, pinned herald-core `develop`
// commit). Total conversions only; no C++ exception ever escapes this file.

#import "HRLCallStateMachine.h"

#include <string>
#include <vector>

#include <herald/call_state_machine.hpp>

@interface HRLCallState ()
@property(nonatomic, readwrite) HRLCallStateKind kind;
@property(nonatomic, copy, readwrite) NSString *callId;
@property(nonatomic, copy, readwrite) NSString *peer;
@property(nonatomic, readwrite) BOOL video;
@property(nonatomic, readwrite) HRLEndReason endReason;
@end

@interface HRLCallEvent ()
@property(nonatomic, readwrite) HRLCallEventKind kind;
@property(nonatomic, copy, readwrite) NSString *callId;
@property(nonatomic, copy, readwrite) NSString *peer;
@property(nonatomic, readwrite) BOOL video;
@end

@interface HRLEffect ()
@property(nonatomic, readwrite) HRLEffectKind kind;
@property(nonatomic, copy, readwrite) NSString *messageType;
@property(nonatomic, readwrite) NSInteger timeoutMs;
@property(nonatomic, readwrite) HRLEndReason reason;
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

static HRLCallStateKind HRLCallStateKindFromCore(herald::CallStateKind kind) {
  switch (kind) {
  case herald::CallStateKind::Idle:
    return HRLCallStateKindIdle;
  case herald::CallStateKind::OutgoingRinging:
    return HRLCallStateKindOutgoingRinging;
  case herald::CallStateKind::IncomingRinging:
    return HRLCallStateKindIncomingRinging;
  case herald::CallStateKind::Connecting:
    return HRLCallStateKindConnecting;
  case herald::CallStateKind::Active:
    return HRLCallStateKindActive;
  case herald::CallStateKind::Reconnecting:
    return HRLCallStateKindReconnecting;
  case herald::CallStateKind::Ended:
    return HRLCallStateKindEnded;
  }
  return HRLCallStateKindIdle;
}

static herald::CallStateKind CoreCallStateKindFromWrapper(HRLCallStateKind kind) {
  switch (kind) {
  case HRLCallStateKindIdle:
    return herald::CallStateKind::Idle;
  case HRLCallStateKindOutgoingRinging:
    return herald::CallStateKind::OutgoingRinging;
  case HRLCallStateKindIncomingRinging:
    return herald::CallStateKind::IncomingRinging;
  case HRLCallStateKindConnecting:
    return herald::CallStateKind::Connecting;
  case HRLCallStateKindActive:
    return herald::CallStateKind::Active;
  case HRLCallStateKindReconnecting:
    return herald::CallStateKind::Reconnecting;
  case HRLCallStateKindEnded:
    return herald::CallStateKind::Ended;
  }
  return herald::CallStateKind::Idle;
}

static HRLEndReason HRLEndReasonFromCore(herald::EndReason reason) {
  switch (reason) {
  case herald::EndReason::Normal:
    return HRLEndReasonNormal;
  case herald::EndReason::Busy:
    return HRLEndReasonBusy;
  case herald::EndReason::Rejected:
    return HRLEndReasonRejected;
  case herald::EndReason::Cancelled:
    return HRLEndReasonCancelled;
  case herald::EndReason::Missed:
    return HRLEndReasonMissed;
  case herald::EndReason::Timeout:
    return HRLEndReasonTimeout;
  case herald::EndReason::Error:
    return HRLEndReasonError;
  }
  return HRLEndReasonNormal;
}

static herald::EndReason CoreEndReasonFromWrapper(HRLEndReason reason) {
  switch (reason) {
  case HRLEndReasonNormal:
    return herald::EndReason::Normal;
  case HRLEndReasonBusy:
    return herald::EndReason::Busy;
  case HRLEndReasonRejected:
    return herald::EndReason::Rejected;
  case HRLEndReasonCancelled:
    return herald::EndReason::Cancelled;
  case HRLEndReasonMissed:
    return herald::EndReason::Missed;
  case HRLEndReasonTimeout:
    return herald::EndReason::Timeout;
  case HRLEndReasonError:
    return herald::EndReason::Error;
  }
  return herald::EndReason::Normal;
}

static herald::CallEvent::Kind CoreCallEventKindFromWrapper(
    HRLCallEventKind kind) {
  switch (kind) {
  case HRLCallEventKindLocalInvite:
    return herald::CallEvent::LocalInvite;
  case HRLCallEventKindLocalAccept:
    return herald::CallEvent::LocalAccept;
  case HRLCallEventKindLocalReject:
    return herald::CallEvent::LocalReject;
  case HRLCallEventKindLocalCancel:
    return herald::CallEvent::LocalCancel;
  case HRLCallEventKindLocalHangup:
    return herald::CallEvent::LocalHangup;
  case HRLCallEventKindRemoteInvite:
    return herald::CallEvent::RemoteInvite;
  case HRLCallEventKindRemoteRinging:
    return herald::CallEvent::RemoteRinging;
  case HRLCallEventKindRemoteAccept:
    return herald::CallEvent::RemoteAccept;
  case HRLCallEventKindRemoteReject:
    return herald::CallEvent::RemoteReject;
  case HRLCallEventKindRemoteBusy:
    return herald::CallEvent::RemoteBusy;
  case HRLCallEventKindRemoteCancel:
    return herald::CallEvent::RemoteCancel;
  case HRLCallEventKindRemoteOffer:
    return herald::CallEvent::RemoteOffer;
  case HRLCallEventKindRemoteAnswer:
    return herald::CallEvent::RemoteAnswer;
  case HRLCallEventKindRemoteIce:
    return herald::CallEvent::RemoteIce;
  case HRLCallEventKindRemoteIceRestart:
    return herald::CallEvent::RemoteIceRestart;
  case HRLCallEventKindRemoteHangup:
    return herald::CallEvent::RemoteHangup;
  case HRLCallEventKindIceConnected:
    return herald::CallEvent::IceConnected;
  case HRLCallEventKindIceFailed:
    return herald::CallEvent::IceFailed;
  case HRLCallEventKindNetworkChanged:
    return herald::CallEvent::NetworkChanged;
  case HRLCallEventKindTimerRingExpired:
    return herald::CallEvent::TimerRingExpired;
  case HRLCallEventKindTimerConnectExpired:
    return herald::CallEvent::TimerConnectExpired;
  case HRLCallEventKindTimerReconnectExpired:
    return herald::CallEvent::TimerReconnectExpired;
  }
  return herald::CallEvent::LocalInvite;
}

static herald::CallState CoreCallStateFromWrapper(HRLCallState *state) {
  herald::CallState core;
  core.kind = CoreCallStateKindFromWrapper(state.kind);
  core.callId = StdStringFromNSString(state.callId);
  core.peer = StdStringFromNSString(state.peer);
  core.video = state.video ? true : false;
  core.reason = CoreEndReasonFromWrapper(state.endReason);
  return core;
}

static HRLCallState *HRLCallStateFromCore(const herald::CallState &state) {
  return [[HRLCallState alloc]
      initWithKind:HRLCallStateKindFromCore(state.kind)
             callId:NSStringFromStdString(state.callId)
               peer:NSStringFromStdString(state.peer)
              video:state.video ? YES : NO
          endReason:HRLEndReasonFromCore(state.reason)];
}

@implementation HRLCallState

- (instancetype)initWithKind:(HRLCallStateKind)kind
                      callId:(NSString *)callId
                        peer:(NSString *)peer
                       video:(BOOL)video
                   endReason:(HRLEndReason)endReason {
  if ((self = [super init])) {
    _kind = kind;
    _callId = callId;
    _peer = peer;
    _video = video;
    _endReason = endReason;
  }
  return self;
}

+ (HRLCallState *)idle {
  return [[HRLCallState alloc] initWithKind:HRLCallStateKindIdle
                                     callId:@""
                                       peer:@""
                                      video:NO
                                  endReason:HRLEndReasonNormal];
}

@end

@implementation HRLCallEvent

- (instancetype)initWithKind:(HRLCallEventKind)kind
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

@implementation HRLEffect

- (instancetype)initWithCoreEffect:(const herald::Effect &)effect {
  if ((self = [super init])) {
    _kind = static_cast<HRLEffectKind>(effect.kind);
    _messageType = NSStringFromStdString(effect.messageType);
    _timeoutMs = effect.timeoutMs;
    _reason = HRLEndReasonFromCore(effect.reason);
  }
  return self;
}

@end

@implementation HRLCallStateMachine {
  herald::CallState _coreState;
}

- (instancetype)initWithState:(HRLCallState *)state {
  if ((self = [super init])) {
    _coreState = CoreCallStateFromWrapper(state);
  }
  return self;
}

- (HRLCallState *)state {
  return HRLCallStateFromCore(_coreState);
}

- (NSArray<HRLEffect *> *)applyWithEvent:(HRLCallEvent *)event {
  herald::CallEvent coreEvent;
  coreEvent.kind = CoreCallEventKindFromWrapper(event.kind);
  coreEvent.callId = StdStringFromNSString(event.callId);
  coreEvent.peer = StdStringFromNSString(event.peer);
  coreEvent.video = event.video ? true : false;

  const herald::Transition transition =
      herald::applyEvent(_coreState, coreEvent);
  _coreState = transition.next;

  NSMutableArray<HRLEffect *> *effects =
      [NSMutableArray arrayWithCapacity:transition.effects.size()];
  for (const herald::Effect &effect : transition.effects) {
    [effects addObject:[[HRLEffect alloc] initWithCoreEffect:effect]];
  }
  return [effects copy];
}

@end
