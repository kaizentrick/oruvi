#import "MusicBridge.h"
#import <AppKit/AppKit.h>
#import "PlayerBridge.h"

// Narrow interface from Music's public scripting dictionary. No private media APIs.
@interface LumaMusicArtwork : SBObject
@property (copy) id rawData;
@property (copy) id data;
@end
@interface LumaMusicTrack : SBObject
@property (copy, readonly) NSString *persistentID;
@property (copy) NSString *name;
@property (copy) NSString *artist;
@property (copy) NSString *album;
@property (readonly) double duration;
- (SBElementArray *)artworks;
@end
@interface LumaMusicApplication : SBApplication
@property (readonly) NSInteger playerState;
@property double playerPosition;
@property (readonly) LumaMusicTrack *currentTrack;
@property BOOL shuffleEnabled;
@property NSInteger songRepeat;
- (void)playpause;
- (void)nextTrack;
- (void)previousTrack;
@end
typedef OruviPlayerBridge<LumaMusicApplication *> LumaBridgeState;
static LumaBridgeState *PlaybackBridge(void) {
    static LumaBridgeState *bridge; static dispatch_once_t once;
    dispatch_once(&once, ^{ bridge = [OruviPlayerBridge new]; }); return bridge;
}
static LumaBridgeState *ArtworkBridge(void) {
    // Separate application proxy and queue: a cover timeout cannot stall the playback clock.
    static LumaBridgeState *bridge; static dispatch_once_t once;
    dispatch_once(&once, ^{ bridge = [OruviPlayerBridge new]; }); return bridge;
}
static NSString *Text(id value) { return [value isKindOfClass:NSString.class] ? value : @""; }
static NSString *Identity(NSString *identifier, NSString *title) {
    return identifier.length ? identifier : [@"stream:" stringByAppendingString:title];
}
static NSDictionary *Failure(LumaBridgeState *bridge) {
    BOOL denied = bridge.error.code == -1743;
    return @{ @"status": denied ? @"denied" : @"error", @"errorCode": @(bridge.error.code),
              @"message": denied ? @"Autoriza Música en Privacidad y seguridad > Automatización." : @"Reconectando con Música…" };
}
NSDictionary<NSString *, id> *LumaReadMusicSnapshot(void) {
    @autoreleasepool {
        LumaBridgeState *bridge = PlaybackBridge();
        if (![bridge connectToRunningPlayer:@"com.apple.Music"]) return @{ @"status": @"notRunning" };
        @try {
            NSInteger state = bridge.app.playerState;
            if (bridge.error) return Failure(bridge);
            if (state == 'kPSS') return @{ @"status": @"stopped" };
            // Resolve the dynamic current-track specifier on EVERY sample. Never use an
            // indefinite metadata cache keyed only by a possibly reused streaming ID.
            LumaMusicTrack *track = [bridge.app.currentTrack get];
            if (bridge.error) return Failure(bridge);
            if (!track) return @{ @"status": @"transition" };
            NSString *title = Text(track.name);
            if (bridge.error) return Failure(bridge);
            if (!title.length) return @{ @"status": @"transition" };
            NSString *identifier = Text(track.persistentID);
            if (bridge.error) return Failure(bridge);
            NSString *artist = Text(track.artist);
            if (bridge.error) return Failure(bridge);
            NSString *album = Text(track.album);
            if (bridge.error) return Failure(bridge);
            double duration = track.duration;
            if (bridge.error) return Failure(bridge);
            // Queue options are not timing-critical. Cache them briefly instead of adding
            // two IPC round trips to every sample; invalidate after an explicit control.
            if (NSProcessInfo.processInfo.systemUptime - bridge.optionsReadAt >= 5 || !bridge.options) {
                BOOL shuffled = bridge.app.shuffleEnabled;
                NSInteger repeated = bridge.app.songRepeat;
                if (!bridge.error) {
                    bridge.options = @{ @"shuffle": @(shuffled), @"repeatMode": @(repeated == 'kAll' ? 1 : (repeated == 'kRp1' ? 2 : 0)) };
                    bridge.optionsReadAt = NSProcessInfo.processInfo.systemUptime;
                }
                if (bridge.error.code == -1743) return Failure(bridge);
                bridge.error = nil;
            }
            double before = NSProcessInfo.processInfo.systemUptime;
            double position = bridge.app.playerPosition;
            double after = NSProcessInfo.processInfo.systemUptime;
            if (bridge.error) return Failure(bridge);
            // Reject a mixed snapshot when Music changes track during the property reads.
            LumaMusicTrack *current = [bridge.app.currentTrack get];
            if (bridge.error) return Failure(bridge);
            NSString *endTitle = Text(current.name);
            if (bridge.error) return Failure(bridge);
            NSString *endID = Text(current.persistentID);
            if (bridge.error) return Failure(bridge);
            if (!identifier.length || [identifier isEqualToString:@"0000000000000000"]) {
                if (![artist isEqualToString:Text(current.artist)] || ![album isEqualToString:Text(current.album)])
                    return bridge.error ? Failure(bridge) : @{ @"status": @"transition" };
            }
            NSInteger endState = bridge.app.playerState;
            if (bridge.error) return Failure(bridge);
            if (![title isEqualToString:endTitle] || ![identifier isEqualToString:endID] || endState != state)
                return @{ @"status": @"transition" };
            NSMutableDictionary *snapshot = [@{ @"status": @"ok", @"id": Identity(identifier, title), @"title": title, @"artist": artist,
                      @"album": album, @"duration": @(isfinite(duration) ? MAX(0, duration) : 0),
                      @"position": @(isfinite(position) ? MAX(0, position) : 0),
                      @"sampleUptime": @((before + after) * 0.5),
                      @"playing": @(endState == 'kPSP') } mutableCopy];
            if (bridge.options) [snapshot addEntriesFromDictionary:bridge.options];
            return snapshot;
        } @catch (NSException *exception) { return @{ @"status": @"error", @"message": @"Reconectando con Música…" }; }
    }
}
NSDictionary<NSString *, id> *LumaMusicCommand(NSString *command, double position, BOOL checkPlayerState) {
    @autoreleasepool {
        LumaBridgeState *bridge = PlaybackBridge();
        if (![bridge connectToRunningPlayer:@"com.apple.Music"]) return @{ @"status": @"notRunning" };
        @try {
            if (checkPlayerState) {
                NSInteger state = bridge.app.playerState;
                if (bridge.error) return Failure(bridge);
                if (state == 'kPSS') return @{ @"status": @"stopped" };
            }
            if ([command isEqualToString:@"toggle"]) [bridge.app playpause];
            else if ([command isEqualToString:@"next"]) [bridge.app nextTrack];
            else if ([command isEqualToString:@"previous"]) [bridge.app previousTrack];
            else if ([command isEqualToString:@"seek"] && isfinite(position)) bridge.app.playerPosition = MAX(0, position);
            else if ([command isEqualToString:@"shuffle"]) {
                BOOL old = bridge.app.shuffleEnabled;
                if (!bridge.error) bridge.app.shuffleEnabled = !old;
                bridge.optionsReadAt = 0;
            }
            else if ([command isEqualToString:@"repeat"]) {
                NSInteger old = bridge.app.songRepeat;
                if (!bridge.error) bridge.app.songRepeat = old == 'kRpO' ? 'kAll' : (old == 'kAll' ? 'kRp1' : 'kRpO');
                bridge.optionsReadAt = 0;
            }
            else return @{ @"status": @"error", @"message": @"Comando no válido." };
            return bridge.error ? Failure(bridge) : @{ @"status": @"ok" };
        } @catch (NSException *exception) { return @{ @"status": @"error", @"message": @"Música no pudo ejecutar el control." }; }
    }
}
static NSData *ArtworkBytes(id raw) {
    NSData *data = nil;
    if ([raw isKindOfClass:NSData.class]) data = raw;
    else if ([raw isKindOfClass:NSAppleEventDescriptor.class]) data = [(NSAppleEventDescriptor *)raw data];
    else if ([raw isKindOfClass:NSImage.class]) data = [(NSImage *)raw TIFFRepresentation];
    return data.length > 0 && data.length <= 8 * 1024 * 1024 ? data : nil;
}
static BOOL MatchesArtworkOwner(LumaMusicTrack *track, LumaBridgeState *bridge, NSString *expectedID,
                                NSString *title, NSString *artist, NSString *album, double duration) {
    if (!track || bridge.error || ![Text(track.name) isEqualToString:title]) return NO;
    if (bridge.error || ![Identity(Text(track.persistentID), title) isEqualToString:expectedID]) return NO;
    if (bridge.error || ![Text(track.artist) isEqualToString:artist]) return NO;
    if (bridge.error || ![Text(track.album) isEqualToString:album]) return NO;
    return !bridge.error && (duration == 0 || fabs(track.duration - duration) <= 0.5) && !bridge.error;
}
NSData *LumaReadMusicArtwork(NSString *expectedID, NSString *expectedTitle, NSString *expectedArtist,
                             NSString *expectedAlbum, double expectedDuration, BOOL (^isCancelled)(void)) {
    @autoreleasepool {
        if (isCancelled()) return nil;
        LumaBridgeState *bridge = ArtworkBridge();
        if (![bridge connectToRunningPlayer:@"com.apple.Music"]) return nil;
        @try {
            LumaMusicTrack *track = [bridge.app.currentTrack get];
            if (isCancelled() || !MatchesArtworkOwner(track, bridge, expectedID, expectedTitle, expectedArtist,
                                                       expectedAlbum, expectedDuration) || isCancelled()) return nil;
            SBElementArray *artworks = [track artworks];
            if (bridge.error || artworks.count == 0 || isCancelled()) return nil;
            LumaMusicArtwork *artwork = [artworks objectAtIndex:0];
            NSData *data = ArtworkBytes(artwork.rawData);
            if (bridge.error.code == -1743 || isCancelled()) return nil;
            bridge.error = nil;
            if (!data) data = ArtworkBytes(artwork.data);
            if (!data || bridge.error || isCancelled()) return nil;
            LumaMusicTrack *current = [bridge.app.currentTrack get];
            return !isCancelled() && MatchesArtworkOwner(current, bridge, expectedID, expectedTitle, expectedArtist,
                                                         expectedAlbum, expectedDuration) ? data : nil;
        } @catch (NSException *exception) { return nil; }
    }
}
void LumaResetMusicBridge(void) { [PlaybackBridge() reset]; }
