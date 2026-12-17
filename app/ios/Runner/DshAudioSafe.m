#import "DshAudioSafe.h"

static NSString *DshAudioDescribe(NSException *exception) {
  NSString *name = exception.name ?: @"NSException";
  NSString *reason = exception.reason ?: @"";
  NSString *text = reason.length > 0 ? [NSString stringWithFormat:@"%@: %@", name, reason] : name;
  // Keep the trace line bounded; the log is a fixed-size ring.
  return [text substringToIndex:MIN(text.length, 160)];
}

NSString *_Nullable DshAudioTryStart(AVAudioEngine *engine) {
  @try {
    [engine prepare];
    NSError *error = nil;
    if (![engine startAndReturnError:&error]) {
      return error.localizedDescription ?: @"engine start failed";
    }
    return nil;
  } @catch (NSException *exception) {
    return DshAudioDescribe(exception);
  }
}

NSString *_Nullable DshAudioTryPlay(AVAudioPlayerNode *player) {
  @try {
    [player play];
    return nil;
  } @catch (NSException *exception) {
    return DshAudioDescribe(exception);
  }
}

NSString *_Nullable DshAudioTryStopNode(AVAudioPlayerNode *player) {
  @try {
    [player stop];
    return nil;
  } @catch (NSException *exception) {
    return DshAudioDescribe(exception);
  }
}

NSString *_Nullable DshAudioTryPlayFile(AVAudioPlayer *player) {
  @try {
    if (![player play]) return @"player refused to start";
    return nil;
  } @catch (NSException *exception) {
    return DshAudioDescribe(exception);
  }
}

NSString *_Nullable DshAudioTryStop(AVAudioEngine *engine) {
  @try {
    [engine stop];
    return nil;
  } @catch (NSException *exception) {
    return DshAudioDescribe(exception);
  }
}

NSString *_Nullable DshAudioTrySchedule(AVAudioPlayerNode *player,
                                        AVAudioPCMBuffer *buffer,
                                        AVAudioPlayerNodeCompletionCallbackType type,
                                        void (^handler)(AVAudioPlayerNodeCompletionCallbackType)) {
  @try {
    [player scheduleBuffer:buffer completionCallbackType:type completionHandler:handler];
    return nil;
  } @catch (NSException *exception) {
    return DshAudioDescribe(exception);
  }
}
