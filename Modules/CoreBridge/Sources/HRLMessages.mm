// HRLMessages implementation: Objective-C++ over the typed bodies in
// include/herald/messages.hpp (pinned herald-core `develop` commit). Building
// uses the core's toBody() (canonical JSON); reading uses the core's fromBody()
// with its ValidationError paths surfaced through NSError userInfo. Total
// conversions only: every C++ error path returns nil + an error value, and no
// C++ exception ever escapes this file.

#import "HRLMessages.h"

#include <optional>
#include <string>
#include <vector>

#include <herald/messages.hpp>

NSString * const HRLBodyErrorDomain = @"io.github.eugenehil.herald.CoreBridge.body";
NSString * const HRLBodyErrorPathKey = @"path";
NSString * const HRLBodyErrorMessageKey = @"message";

// --- string/JSON conversion helpers ---

// The core only produces valid UTF-8, so these conversions are total; on the
// impossible path they yield an empty string instead of nil to honor the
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

static std::optional<std::string> OptionalStdStringFromNSString(
    NSString *value) {
  return value != nil ? std::optional<std::string>(StdStringFromNSString(value))
                      : std::nullopt;
}

static NSString *OptionalNSStringFromStdString(
    const std::optional<std::string> &value) {
  return value.has_value() ? NSStringFromStdString(*value) : nil;
}

// dump() only throws on invalid UTF-8, which NSString-backed strings cannot
// contain; an empty string keeps the boundary exception-free.
static NSString *JsonStringFromValue(const nlohmann::json &value) {
  try {
    return NSStringFromStdString(value.dump());
  } catch (const std::exception &) {
    return @"";
  }
}

static void FillError(NSError **error, const char *path, const char *message,
                      NSString *description) {
  if (error == nullptr) {
    return;
  }
  *error = [NSError
      errorWithDomain:HRLBodyErrorDomain
                 code:HRLBodyErrorInvalid
             userInfo:@{
               NSLocalizedDescriptionKey : description ?: @"invalid body",
               HRLBodyErrorPathKey : path != nullptr ? @(path) : @"",
               HRLBodyErrorMessageKey : message != nullptr ? @(message) : @"",
             }];
}

// Surfaces the core's validation errors: the first error's path and message
// land in the userInfo keys, all errors join into the description.
static void FillErrorFromValidations(
    NSError **error, const std::vector<herald::ValidationError> &errors) {
  if (error == nullptr) {
    return;
  }
  NSMutableString *description = [NSMutableString string];
  for (const herald::ValidationError &validationError : errors) {
    if (description.length > 0) {
      [description appendString:@"; "];
    }
    [description appendFormat:@"%@: %@", NSStringFromStdString(validationError.path),
                              NSStringFromStdString(validationError.message)];
  }
  if (errors.empty()) {
    FillError(error, "", "invalid body", description);
    return;
  }
  FillError(error, errors.front().path.c_str(),
            errors.front().message.c_str(), description);
}

// Parses a body JSON string; nil plus an error when the input is not JSON.
static std::optional<nlohmann::json> ParseBodyJSON(NSString *bodyJSON,
                                                   NSError **error) {
  const std::string input = StdStringFromNSString(bodyJSON);
  nlohmann::json parsed = nlohmann::json::parse(input.begin(), input.end(),
                                                /*callback=*/nullptr,
                                                /*allow_exceptions=*/false);
  if (parsed.is_discarded()) {
    FillError(error, "", "invalid JSON", nil);
    return std::nullopt;
  }
  return parsed;
}

// Parses and validates through the core's fromBody; nil plus an error when
// anything failed. `parse` is the per-class fromBody lambda.
template <typename T>
static std::optional<T> ValidateBody(NSString *bodyJSON, NSError **error) {
  const std::optional<nlohmann::json> parsed = ParseBodyJSON(bodyJSON, error);
  if (!parsed.has_value()) {
    return std::nullopt;
  }
  std::vector<herald::ValidationError> errors;
  std::optional<T> body = T::fromBody(*parsed, errors);
  if (!body.has_value() || !errors.empty()) {
    FillErrorFromValidations(error, errors);
    return std::nullopt;
  }
  return body;
}

// --- FileMeta / MessageRecord / FileManifest shared conversions ---

static HRLFileMeta *HRLFileMetaFromCore(const herald::FileMeta &meta) {
  return [[HRLFileMeta alloc] initWithName:NSStringFromStdString(meta.name)
                                     size:meta.size
                                   sha256:NSStringFromStdString(meta.sha256)
                                transport:NSStringFromStdString(meta.transport)
                                   fileId:NSStringFromStdString(meta.fileId)];
}

static herald::FileMeta CoreFileMetaFromWrapper(HRLFileMeta *meta) {
  herald::FileMeta core;
  core.name = StdStringFromNSString(meta.name);
  core.size = meta.size;
  core.sha256 = StdStringFromNSString(meta.sha256);
  core.transport = StdStringFromNSString(meta.transport);
  core.fileId = StdStringFromNSString(meta.fileId);
  return core;
}

static HRLMessageRecord *HRLMessageRecordFromCore(
    const herald::MessageRecord &record) {
  return [[HRLMessageRecord alloc]
      initWithIdentifier:NSStringFromStdString(record.id)
                    from:NSStringFromStdString(record.from)
                      to:NSStringFromStdString(record.to)
                    text:NSStringFromStdString(record.text)
                    file:record.file.has_value()
                             ? HRLFileMetaFromCore(*record.file)
                             : nil
                    seq:record.seq
                     ts:record.ts];
}

static herald::MessageRecord CoreMessageRecordFromWrapper(
    HRLMessageRecord *record) {
  herald::MessageRecord core;
  core.id = StdStringFromNSString(record.identifier);
  core.from = StdStringFromNSString(record.from);
  core.to = StdStringFromNSString(record.to);
  core.text = StdStringFromNSString(record.text);
  core.file = record.file != nil
                  ? std::optional<herald::FileMeta>(
                        CoreFileMetaFromWrapper(record.file))
                  : std::nullopt;
  core.seq = record.seq;
  core.ts = record.ts;
  return core;
}

static herald::FileManifest CoreFileManifestFromWrapper(HRLFileManifest *manifest) {
  herald::FileManifest core;
  core.name = StdStringFromNSString(manifest.name);
  core.size = manifest.size;
  core.sha256Hex = StdStringFromNSString(manifest.sha256Hex);
  core.chunkSize = manifest.chunkSize;
  core.chunkCount = manifest.chunkCount;
  return core;
}

// --- session family ---

@interface HRLSessionHello ()
@property(nonatomic, copy, readwrite) NSString *user;
@property(nonatomic, copy, readwrite) NSString *device;
@end

@implementation HRLSessionHello

- (instancetype)initWithUser:(NSString *)user device:(NSString *)device {
  if ((self = [super init])) {
    _user = user;
    _device = device;
  }
  return self;
}

- (NSString *)bodyJSON {
  herald::SessionHello body;
  body.user = StdStringFromNSString(_user);
  body.device = StdStringFromNSString(_device);
  return JsonStringFromValue(body.toBody());
}

+ (instancetype)fromBodyJSONString:(NSString *)bodyJSON error:(NSError **)error {
  const std::optional<herald::SessionHello> body =
      ValidateBody<herald::SessionHello>(bodyJSON, error);
  if (!body.has_value()) {
    return nil;
  }
  return [[self alloc] initWithUser:NSStringFromStdString(body->user)
                             device:NSStringFromStdString(body->device)];
}

@end

@interface HRLSessionError ()
@property(nonatomic, copy, readwrite) NSString *code;
@property(nonatomic, copy, readwrite) NSString *detail;
@end

@implementation HRLSessionError

- (instancetype)initWithCode:(NSString *)code detail:(NSString *)detail {
  if ((self = [super init])) {
    _code = code;
    _detail = detail;
  }
  return self;
}

- (NSString *)bodyJSON {
  herald::SessionError body;
  body.code = StdStringFromNSString(_code);
  body.detail = StdStringFromNSString(_detail);
  return JsonStringFromValue(body.toBody());
}

+ (instancetype)fromBodyJSONString:(NSString *)bodyJSON error:(NSError **)error {
  const std::optional<herald::SessionError> body =
      ValidateBody<herald::SessionError>(bodyJSON, error);
  if (!body.has_value()) {
    return nil;
  }
  return [[self alloc] initWithCode:NSStringFromStdString(body->code)
                             detail:NSStringFromStdString(body->detail)];
}

@end

// --- presence family ---

@interface HRLPresenceChanged ()
@property(nonatomic, copy, readwrite) NSString *user;
@property(nonatomic, readwrite) BOOL online;
@end

@implementation HRLPresenceChanged

- (instancetype)initWithUser:(NSString *)user online:(BOOL)online {
  if ((self = [super init])) {
    _user = user;
    _online = online;
  }
  return self;
}

- (NSString *)bodyJSON {
  herald::PresenceChanged body;
  body.user = StdStringFromNSString(_user);
  body.online = _online;
  return JsonStringFromValue(body.toBody());
}

+ (instancetype)fromBodyJSONString:(NSString *)bodyJSON error:(NSError **)error {
  const std::optional<herald::PresenceChanged> body =
      ValidateBody<herald::PresenceChanged>(bodyJSON, error);
  if (!body.has_value()) {
    return nil;
  }
  return [[self alloc] initWithUser:NSStringFromStdString(body->user)
                             online:body->online ? YES : NO];
}

@end

// --- call family ---

@interface HRLCallInvite ()
@property(nonatomic, copy, readwrite) NSString *callId;
@property(nonatomic, copy, readwrite) NSString *to;
@property(nonatomic, copy, readwrite) NSString *media;
@end

@implementation HRLCallInvite

- (instancetype)initWithCallId:(NSString *)callId to:(NSString *)to media:(NSString *)media {
  if ((self = [super init])) {
    _callId = callId;
    _to = to;
    _media = media;
  }
  return self;
}

- (NSString *)bodyJSON {
  herald::CallInvite body;
  body.callId = StdStringFromNSString(_callId);
  body.to = StdStringFromNSString(_to);
  body.media = StdStringFromNSString(_media);
  return JsonStringFromValue(body.toBody());
}

+ (instancetype)fromBodyJSONString:(NSString *)bodyJSON error:(NSError **)error {
  const std::optional<herald::CallInvite> body =
      ValidateBody<herald::CallInvite>(bodyJSON, error);
  if (!body.has_value()) {
    return nil;
  }
  return [[self alloc] initWithCallId:NSStringFromStdString(body->callId)
                                   to:NSStringFromStdString(body->to)
                                media:NSStringFromStdString(body->media)];
}

@end

@interface HRLCallRef ()
@property(nonatomic, copy, readwrite) NSString *callId;
@end

@implementation HRLCallRef

- (instancetype)initWithCallId:(NSString *)callId {
  if ((self = [super init])) {
    _callId = callId;
  }
  return self;
}

- (NSString *)bodyJSON {
  herald::CallRef body;
  body.callId = StdStringFromNSString(_callId);
  return JsonStringFromValue(body.toBody());
}

+ (instancetype)fromBodyJSONString:(NSString *)bodyJSON error:(NSError **)error {
  const std::optional<herald::CallRef> body =
      ValidateBody<herald::CallRef>(bodyJSON, error);
  if (!body.has_value()) {
    return nil;
  }
  return [[self alloc] initWithCallId:NSStringFromStdString(body->callId)];
}

@end

@interface HRLCallSdp ()
@property(nonatomic, copy, readwrite) NSString *callId;
@property(nonatomic, copy, readwrite) NSString *sdp;
@end

@implementation HRLCallSdp

- (instancetype)initWithCallId:(NSString *)callId sdp:(NSString *)sdp {
  if ((self = [super init])) {
    _callId = callId;
    _sdp = sdp;
  }
  return self;
}

- (NSString *)bodyJSON {
  herald::CallSdp body;
  body.callId = StdStringFromNSString(_callId);
  body.sdp = StdStringFromNSString(_sdp);
  return JsonStringFromValue(body.toBody());
}

+ (instancetype)fromBodyJSONString:(NSString *)bodyJSON error:(NSError **)error {
  const std::optional<herald::CallSdp> body =
      ValidateBody<herald::CallSdp>(bodyJSON, error);
  if (!body.has_value()) {
    return nil;
  }
  return [[self alloc] initWithCallId:NSStringFromStdString(body->callId)
                                  sdp:NSStringFromStdString(body->sdp)];
}

@end

@interface HRLCallIce ()
@property(nonatomic, copy, readwrite) NSString *callId;
@property(nonatomic, copy, readwrite) NSString *candidate;
@property(nonatomic, copy, readwrite) NSString *sdpMid;
@property(nonatomic, readwrite) int sdpMLineIndex;
@end

@implementation HRLCallIce

- (instancetype)initWithCallId:(NSString *)callId
                     candidate:(NSString *)candidate
                        sdpMid:(NSString *)sdpMid
                 sdpMLineIndex:(int)sdpMLineIndex {
  if ((self = [super init])) {
    _callId = callId;
    _candidate = candidate;
    _sdpMid = sdpMid;
    _sdpMLineIndex = sdpMLineIndex;
  }
  return self;
}

- (NSString *)bodyJSON {
  herald::CallIce body;
  body.callId = StdStringFromNSString(_callId);
  body.candidate = StdStringFromNSString(_candidate);
  body.sdpMid = StdStringFromNSString(_sdpMid);
  body.sdpMLineIndex = _sdpMLineIndex;
  return JsonStringFromValue(body.toBody());
}

+ (instancetype)fromBodyJSONString:(NSString *)bodyJSON error:(NSError **)error {
  const std::optional<herald::CallIce> body =
      ValidateBody<herald::CallIce>(bodyJSON, error);
  if (!body.has_value()) {
    return nil;
  }
  return [[self alloc] initWithCallId:NSStringFromStdString(body->callId)
                            candidate:NSStringFromStdString(body->candidate)
                               sdpMid:NSStringFromStdString(body->sdpMid)
                        sdpMLineIndex:body->sdpMLineIndex];
}

@end

@interface HRLCallEnd ()
@property(nonatomic, copy, readwrite) NSString *callId;
@property(nonatomic, copy, readwrite, nullable) NSString *reason;
@end

@implementation HRLCallEnd

- (instancetype)initWithCallId:(NSString *)callId reason:(NSString *)reason {
  if ((self = [super init])) {
    _callId = callId;
    _reason = reason;
  }
  return self;
}

- (NSString *)bodyJSON {
  herald::CallEnd body;
  body.callId = StdStringFromNSString(_callId);
  body.reason = OptionalStdStringFromNSString(_reason);
  return JsonStringFromValue(body.toBody());
}

+ (instancetype)fromBodyJSONString:(NSString *)bodyJSON error:(NSError **)error {
  const std::optional<herald::CallEnd> body =
      ValidateBody<herald::CallEnd>(bodyJSON, error);
  if (!body.has_value()) {
    return nil;
  }
  return [[self alloc] initWithCallId:NSStringFromStdString(body->callId)
                               reason:OptionalNSStringFromStdString(body->reason)];
}

@end

// --- msg family ---

@interface HRLFileMeta ()
@property(nonatomic, copy, readwrite) NSString *name;
@property(nonatomic, readwrite) int64_t size;
@property(nonatomic, copy, readwrite) NSString *sha256;
@property(nonatomic, copy, readwrite) NSString *transport;
@property(nonatomic, copy, readwrite) NSString *fileId;
@end

@implementation HRLFileMeta

- (instancetype)initWithName:(NSString *)name
                        size:(int64_t)size
                      sha256:(NSString *)sha256
                   transport:(NSString *)transport
                      fileId:(NSString *)fileId {
  if ((self = [super init])) {
    _name = name;
    _size = size;
    _sha256 = sha256;
    _transport = transport;
    _fileId = fileId;
  }
  return self;
}

- (NSString *)bodyJSON {
  return JsonStringFromValue(CoreFileMetaFromWrapper(self).toBody());
}

+ (instancetype)fromBodyJSONString:(NSString *)bodyJSON error:(NSError **)error {
  const std::optional<herald::FileMeta> body =
      ValidateBody<herald::FileMeta>(bodyJSON, error);
  if (!body.has_value()) {
    return nil;
  }
  return HRLFileMetaFromCore(*body);
}

@end

@interface HRLMessageRecord ()
@property(nonatomic, copy, readwrite) NSString *identifier;
@property(nonatomic, copy, readwrite) NSString *from;
@property(nonatomic, copy, readwrite) NSString *to;
@property(nonatomic, copy, readwrite) NSString *text;
@property(nonatomic, strong, readwrite, nullable) HRLFileMeta *file;
@property(nonatomic, readwrite) int64_t seq;
@property(nonatomic, readwrite) int64_t ts;
@end

@implementation HRLMessageRecord

- (instancetype)initWithIdentifier:(NSString *)identifier
                              from:(NSString *)from
                                to:(NSString *)to
                              text:(NSString *)text
                              file:(HRLFileMeta *)file
                              seq:(int64_t)seq
                               ts:(int64_t)ts {
  if ((self = [super init])) {
    _identifier = identifier;
    _from = from;
    _to = to;
    _text = text;
    _file = file;
    _seq = seq;
    _ts = ts;
  }
  return self;
}

- (NSString *)bodyJSON {
  return JsonStringFromValue(CoreMessageRecordFromWrapper(self).toBody());
}

+ (instancetype)fromBodyJSONString:(NSString *)bodyJSON error:(NSError **)error {
  const std::optional<herald::MessageRecord> body =
      ValidateBody<herald::MessageRecord>(bodyJSON, error);
  if (!body.has_value()) {
    return nil;
  }
  return HRLMessageRecordFromCore(*body);
}

@end

@interface HRLMsgSend ()
@property(nonatomic, copy, readwrite) NSString *identifier;
@property(nonatomic, copy, readwrite) NSString *to;
@property(nonatomic, copy, readwrite) NSString *text;
@property(nonatomic, strong, readwrite, nullable) HRLFileMeta *file;
@end

@implementation HRLMsgSend

- (instancetype)initWithIdentifier:(NSString *)identifier
                                to:(NSString *)to
                              text:(NSString *)text
                              file:(HRLFileMeta *)file {
  if ((self = [super init])) {
    _identifier = identifier;
    _to = to;
    _text = text;
    _file = file;
  }
  return self;
}

- (NSString *)bodyJSON {
  herald::MsgSend body;
  body.id = StdStringFromNSString(_identifier);
  body.to = StdStringFromNSString(_to);
  body.text = StdStringFromNSString(_text);
  body.file = _file != nil ? std::optional<herald::FileMeta>(
                                 CoreFileMetaFromWrapper(_file))
                           : std::nullopt;
  return JsonStringFromValue(body.toBody());
}

+ (instancetype)fromBodyJSONString:(NSString *)bodyJSON error:(NSError **)error {
  const std::optional<herald::MsgSend> body =
      ValidateBody<herald::MsgSend>(bodyJSON, error);
  if (!body.has_value()) {
    return nil;
  }
  return [[self alloc]
      initWithIdentifier:NSStringFromStdString(body->id)
                      to:NSStringFromStdString(body->to)
                    text:NSStringFromStdString(body->text)
                    file:body->file.has_value() ? HRLFileMetaFromCore(*body->file)
                                                : nil];
}

@end

@interface HRLMsgStored ()
@property(nonatomic, copy, readwrite) NSString *identifier;
@property(nonatomic, readwrite) int64_t seq;
@property(nonatomic, readwrite) int64_t ts;
@end

@implementation HRLMsgStored

- (instancetype)initWithIdentifier:(NSString *)identifier seq:(int64_t)seq ts:(int64_t)ts {
  if ((self = [super init])) {
    _identifier = identifier;
    _seq = seq;
    _ts = ts;
  }
  return self;
}

- (NSString *)bodyJSON {
  herald::MsgStored body;
  body.id = StdStringFromNSString(_identifier);
  body.seq = _seq;
  body.ts = _ts;
  return JsonStringFromValue(body.toBody());
}

+ (instancetype)fromBodyJSONString:(NSString *)bodyJSON error:(NSError **)error {
  const std::optional<herald::MsgStored> body =
      ValidateBody<herald::MsgStored>(bodyJSON, error);
  if (!body.has_value()) {
    return nil;
  }
  return [[self alloc] initWithIdentifier:NSStringFromStdString(body->id)
                                     seq:body->seq
                                      ts:body->ts];
}

@end

@interface HRLMsgDeliver ()
@property(nonatomic, strong, readwrite) HRLMessageRecord *message;
@end

@implementation HRLMsgDeliver

- (instancetype)initWithMessage:(HRLMessageRecord *)message {
  if ((self = [super init])) {
    _message = message;
  }
  return self;
}

- (NSString *)bodyJSON {
  herald::MsgDeliver body;
  body.message = CoreMessageRecordFromWrapper(_message);
  return JsonStringFromValue(body.toBody());
}

+ (instancetype)fromBodyJSONString:(NSString *)bodyJSON error:(NSError **)error {
  const std::optional<herald::MsgDeliver> body =
      ValidateBody<herald::MsgDeliver>(bodyJSON, error);
  if (!body.has_value()) {
    return nil;
  }
  return [[self alloc] initWithMessage:HRLMessageRecordFromCore(body->message)];
}

@end

@interface HRLMsgAck ()
@property(nonatomic, copy, readwrite) NSString *conversation;
@property(nonatomic, readwrite) int64_t uptoSeq;
@end

@implementation HRLMsgAck

- (instancetype)initWithConversation:(NSString *)conversation uptoSeq:(int64_t)uptoSeq {
  if ((self = [super init])) {
    _conversation = conversation;
    _uptoSeq = uptoSeq;
  }
  return self;
}

- (NSString *)bodyJSON {
  herald::MsgAck body;
  body.conversation = StdStringFromNSString(_conversation);
  body.uptoSeq = _uptoSeq;
  return JsonStringFromValue(body.toBody());
}

+ (instancetype)fromBodyJSONString:(NSString *)bodyJSON error:(NSError **)error {
  const std::optional<herald::MsgAck> body =
      ValidateBody<herald::MsgAck>(bodyJSON, error);
  if (!body.has_value()) {
    return nil;
  }
  return [[self alloc] initWithConversation:NSStringFromStdString(body->conversation)
                                     uptoSeq:body->uptoSeq];
}

@end

@interface HRLMsgSync ()
@property(nonatomic, copy, readwrite) NSString *conversation;
@property(nonatomic, readwrite) int64_t afterSeq;
@end

@implementation HRLMsgSync

- (instancetype)initWithConversation:(NSString *)conversation afterSeq:(int64_t)afterSeq {
  if ((self = [super init])) {
    _conversation = conversation;
    _afterSeq = afterSeq;
  }
  return self;
}

- (NSString *)bodyJSON {
  herald::MsgSync body;
  body.conversation = StdStringFromNSString(_conversation);
  body.afterSeq = _afterSeq;
  return JsonStringFromValue(body.toBody());
}

+ (instancetype)fromBodyJSONString:(NSString *)bodyJSON error:(NSError **)error {
  const std::optional<herald::MsgSync> body =
      ValidateBody<herald::MsgSync>(bodyJSON, error);
  if (!body.has_value()) {
    return nil;
  }
  return [[self alloc] initWithConversation:NSStringFromStdString(body->conversation)
                                    afterSeq:body->afterSeq];
}

@end

// --- file family ---

@interface HRLFileOffer ()
@property(nonatomic, copy, readwrite) NSString *callId;
@property(nonatomic, copy, readwrite) NSString *fileId;
@property(nonatomic, strong, readwrite) HRLFileManifest *manifest;
@end

@implementation HRLFileOffer

- (instancetype)initWithCallId:(NSString *)callId
                        fileId:(NSString *)fileId
                      manifest:(HRLFileManifest *)manifest {
  if ((self = [super init])) {
    _callId = callId;
    _fileId = fileId;
    _manifest = manifest;
  }
  return self;
}

- (NSString *)bodyJSON {
  herald::FileOffer body;
  body.callId = StdStringFromNSString(_callId);
  body.fileId = StdStringFromNSString(_fileId);
  body.manifest = CoreFileManifestFromWrapper(_manifest);
  return JsonStringFromValue(body.toBody());
}

+ (instancetype)fromBodyJSONString:(NSString *)bodyJSON error:(NSError **)error {
  const std::optional<herald::FileOffer> body =
      ValidateBody<herald::FileOffer>(bodyJSON, error);
  if (!body.has_value()) {
    return nil;
  }
  const herald::FileManifest &manifest = body->manifest;
  return [[self alloc]
      initWithCallId:NSStringFromStdString(body->callId)
              fileId:NSStringFromStdString(body->fileId)
            manifest:[[HRLFileManifest alloc]
                         initWithName:NSStringFromStdString(manifest.name)
                                 size:manifest.size
                            sha256Hex:NSStringFromStdString(manifest.sha256Hex)
                            chunkSize:manifest.chunkSize
                           chunkCount:manifest.chunkCount]];
}

@end

@interface HRLFileAccept ()
@property(nonatomic, copy, readwrite) NSString *callId;
@property(nonatomic, copy, readwrite) NSString *fileId;
@end

@implementation HRLFileAccept

- (instancetype)initWithCallId:(NSString *)callId fileId:(NSString *)fileId {
  if ((self = [super init])) {
    _callId = callId;
    _fileId = fileId;
  }
  return self;
}

- (NSString *)bodyJSON {
  herald::FileAccept body;
  body.callId = StdStringFromNSString(_callId);
  body.fileId = StdStringFromNSString(_fileId);
  return JsonStringFromValue(body.toBody());
}

+ (instancetype)fromBodyJSONString:(NSString *)bodyJSON error:(NSError **)error {
  const std::optional<herald::FileAccept> body =
      ValidateBody<herald::FileAccept>(bodyJSON, error);
  if (!body.has_value()) {
    return nil;
  }
  return [[self alloc] initWithCallId:NSStringFromStdString(body->callId)
                               fileId:NSStringFromStdString(body->fileId)];
}

@end

@interface HRLFileCancel ()
@property(nonatomic, copy, readwrite) NSString *callId;
@property(nonatomic, copy, readwrite) NSString *fileId;
@property(nonatomic, copy, readwrite) NSString *reason;
@end

@implementation HRLFileCancel

- (instancetype)initWithCallId:(NSString *)callId fileId:(NSString *)fileId reason:(NSString *)reason {
  if ((self = [super init])) {
    _callId = callId;
    _fileId = fileId;
    _reason = reason;
  }
  return self;
}

- (NSString *)bodyJSON {
  herald::FileCancel body;
  body.callId = StdStringFromNSString(_callId);
  body.fileId = StdStringFromNSString(_fileId);
  body.reason = StdStringFromNSString(_reason);
  return JsonStringFromValue(body.toBody());
}

+ (instancetype)fromBodyJSONString:(NSString *)bodyJSON error:(NSError **)error {
  const std::optional<herald::FileCancel> body =
      ValidateBody<herald::FileCancel>(bodyJSON, error);
  if (!body.has_value()) {
    return nil;
  }
  return [[self alloc] initWithCallId:NSStringFromStdString(body->callId)
                               fileId:NSStringFromStdString(body->fileId)
                               reason:NSStringFromStdString(body->reason)];
}

@end
