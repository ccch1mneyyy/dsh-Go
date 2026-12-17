#import <Foundation/Foundation.h>
#import <AVFAudio/AVFAudio.h>

NS_ASSUME_NONNULL_BEGIN

/// AVAudioEngine and AVAudioPlayerNode raise Objective-C exceptions from their
/// C++ internals (for example "player started when engine not running") instead
/// of returning NSError. Swift cannot catch those, so an audio-route change in
/// the middle of a call would abort the whole app. These wrappers convert such
/// exceptions into a returned message.

/// Returns nil when the engine started, otherwise the exception description.
FOUNDATION_EXPORT NSString *_Nullable DshAudioTryStart(AVAudioEngine *engine);

/// Returns nil when playback started, otherwise the exception description.
FOUNDATION_EXPORT NSString *_Nullable DshAudioTryPlay(AVAudioPlayerNode *player);

/// Returns nil when the player stopped, otherwise the exception description.
/// Stopping a node whose engine already died raises from C++ internals too.
FOUNDATION_EXPORT NSString *_Nullable DshAudioTryStopNode(AVAudioPlayerNode *player);

/// The file-based player raises the same way ("player not prepared", a session
/// that was taken away), and a voice message, media clip or the background
/// silence must not abort the app either.
FOUNDATION_EXPORT NSString *_Nullable DshAudioTryPlayFile(AVAudioPlayer *player);

/// Returns nil when the engine stopped, otherwise the exception description.
/// Tearing down a graph whose IO unit is already gone can raise as well.
FOUNDATION_EXPORT NSString *_Nullable DshAudioTryStop(AVAudioEngine *engine);

/// Returns nil when the buffer was scheduled, otherwise the exception
/// description. The completion handler runs on the audio thread as usual.
FOUNDATION_EXPORT NSString *_Nullable DshAudioTrySchedule(AVAudioPlayerNode *player,
                                                          AVAudioPCMBuffer *buffer,
                                                          AVAudioPlayerNodeCompletionCallbackType type,
                                                          void (^handler)(AVAudioPlayerNodeCompletionCallbackType));

NS_ASSUME_NONNULL_END
