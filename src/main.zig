const std = @import("std");
const clap = @import("clap");

const Gui = @import("platform.zig").Gui;
const Audio = @import("Audio.zig");
const BytePusher = @import("BytePusher.zig");

const params = clap.parseParamsComptime(
    \\-h, --help    Display this help and exit.
    \\<str>...      Path to BytePusher ROM.
    \\
);

const log = std.log.scoped(.main);

pub fn main() !void {
    var gpa = std.heap.DebugAllocator(.{}){};
    defer std.debug.assert(gpa.deinit() == .ok);

    const allocator = gpa.allocator();

    var diag: clap.Diagnostic = .{};
    var res = clap.parse(clap.Help, &params, clap.parsers.default, .{ .diagnostic = &diag, .allocator = allocator }) catch |err| {
        try diag.reportToFile(.stderr(), err);
        return err;
    };
    defer res.deinit();

    // NB(paoda): 0 is the first positional argument
    switch (res.positionals[0].len) {
        1 => {
            var gui: Gui = try .init(allocator);
            defer gui.deinit(allocator);

            var bp: BytePusher = try .init(allocator, res.positionals[0][0]);
            defer bp.deinit(allocator);

            try gui.run(&bp);
        },
        0 => return error.no_file_provided,
        else => return error.more_than_one_file_provided,
    }
}
