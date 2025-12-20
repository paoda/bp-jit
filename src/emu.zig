const std = @import("std");

const FrameCounter = @import("util.zig").FrameCounter;
const Audio = @import("Audio.zig");
const BytePusher = @import("BytePusher.zig");
const FrameBuffer = @import("platform.zig").FrameBuffer;

const cycles_per_frame = 0x10000;

const log = std.log.scoped(.emu);

pub fn run(bp: *BytePusher, fb: *FrameBuffer, audio: *Audio, quit: *std.atomic.Value(bool), counter: *FrameCounter) void {
    var frame_limiter = std.time.Timer.start() catch unreachable;

    while (!quit.load(.monotonic)) {

        // jit.runFrame(bp); // 2x faster on my laptop
        interp.runFrame(bp);

        const addr: u24 = bp.read(u16, 0x000006);
        const sample_ptr = bp.memory[addr << 8 ..][0..0x100];

        audio.push(sample_ptr) catch log.err("failed to append to audio queue", .{});

        bp.updateFrameBuffer(fb.get(.guest));
        fb.swap();
        counter.tick();

        // TODO: Less bad version of this please
        while (frame_limiter.read() < 16666666) std.atomic.spinLoopHint();
        frame_limiter.reset();
    }
}

const interp = struct {
    fn runFrame(bp: *BytePusher) void {
        bp.pc = bp.fetch();

        for (0..cycles_per_frame) |_|
            bp.step();
    }
};

const jit = struct {
    fn runFrame(bp: *BytePusher) void {
        bp.pc = bp.fetch();

        var cycles: u32 = 0;
        while (cycles < cycles_per_frame) {
            cycles += bp.jit.execute(bp);
        }
    }
};
