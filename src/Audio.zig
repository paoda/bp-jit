const std = @import("std");
const c = @import("lib.zig").c;

const Allocator = std.mem.Allocator;

const AudioQueue = @import("util.zig").AudioQueue;
const Audio = @This();
const log = std.log.scoped(.audio);

const errify = @import("lib.zig").errify;

stream: *c.SDL_AudioStream,

pub fn init() !Audio {
    // 256 samples a frame @ 60Hz, Mono Audio
    const desired: c.SDL_AudioSpec = .{ .freq = 15360, .format = c.SDL_AUDIO_S8, .channels = 1 };

    const stream = try errify(c.SDL_OpenAudioDeviceStream(c.SDL_AUDIO_DEVICE_DEFAULT_PLAYBACK, &desired, null, null));
    errdefer c.SDL_DestroyAudioStream(stream);

    return .{ .stream = stream };
}

pub fn push(self: Audio, buf: *const [256]u8) !void {
    try errify(c.SDL_PutAudioStreamData(self.stream, buf, buf.len));
}

pub fn deinit(self: Audio, _: Allocator) void {
    c.SDL_DestroyAudioStream(self.stream);
}
