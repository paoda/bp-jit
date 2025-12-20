const c = @import("lib.zig").c;
const std = @import("std");
const gl = @import("gl");
const zgui = @import("zgui");
const emu = @import("emu.zig");

const Allocator = std.mem.Allocator;
const BytePusher = @import("BytePusher.zig");
const FrameCounter = @import("util.zig").FrameCounter;
const Audio = @import("Audio.zig");

const win_width = 1280;
const win_height = 720;

const bp_width = BytePusher.width;
const bp_height = BytePusher.height;

const errify = @import("lib.zig").errify;

var gl_procs: gl.ProcTable = undefined;

const title = "BytePusher JIT (?)";

pub const Gui = struct {
    const log = std.log.scoped(.gui);

    window: *c.SDL_Window,
    ctx: *c.SDL_GLContextState,

    framebuffer: FrameBuffer,
    audio: Audio,

    pub fn init(allocator: Allocator) !Gui {
        errdefer |err| if (err == error.sdl_error) log.err("SDL Error: {s}", .{c.SDL_GetError()});

        c.SDL_SetMainReady();

        try errify(c.SDL_Init(c.SDL_INIT_AUDIO | c.SDL_INIT_VIDEO | c.SDL_INIT_EVENTS));

        try errify(c.SDL_SetAppMetadata(title, "0.1.0", "moe.paoda.bp-jit"));
        try errify(c.SDL_GL_SetAttribute(c.SDL_GL_CONTEXT_MAJOR_VERSION, gl.info.version_major));
        try errify(c.SDL_GL_SetAttribute(c.SDL_GL_CONTEXT_MINOR_VERSION, gl.info.version_minor));
        try errify(c.SDL_GL_SetAttribute(c.SDL_GL_CONTEXT_PROFILE_MASK, c.SDL_GL_CONTEXT_PROFILE_CORE));
        try errify(c.SDL_GL_SetAttribute(c.SDL_GL_CONTEXT_FLAGS, c.SDL_GL_CONTEXT_FORWARD_COMPATIBLE_FLAG));

        const window: *c.SDL_Window = try errify(c.SDL_CreateWindow(title, win_width, win_height, c.SDL_WINDOW_OPENGL));
        errdefer c.SDL_DestroyWindow(window);

        const ctx = try errify(c.SDL_GL_CreateContext(window));
        errdefer errify(c.SDL_GL_DestroyContext(ctx)) catch {};

        try errify(c.SDL_GL_MakeCurrent(window, ctx));
        errdefer errify(c.SDL_GL_MakeCurrent(window, null)) catch {};

        if (!gl_procs.init(c.SDL_GL_GetProcAddress)) return error.sdl_gl_init_failed;

        gl.makeProcTableCurrent(&gl_procs);
        errdefer gl.makeProcTableCurrent(null);

        try errify(c.SDL_GL_SetSwapInterval(1));

        zgui.init(allocator);
        zgui.backend.init(window, ctx);

        return .{
            .window = window,
            .ctx = ctx,
            .audio = try Audio.init(),

            .framebuffer = try FrameBuffer.init(allocator),
        };
    }

    pub fn deinit(self: Gui, allocator: Allocator) void {
        // Deinit Imgui
        zgui.backend.deinit();
        zgui.deinit();

        self.framebuffer.deinit(allocator);

        errify(c.SDL_GL_DestroyContext(self.ctx)) catch {};
        c.SDL_DestroyWindow(self.window);
        c.SDL_Quit();
    }

    pub fn run(self: *Gui, bp: *BytePusher) !void {
        const vao_id = opengl_impl.vao();
        defer gl.DeleteVertexArrays(1, vao_id[0..]);

        const emu_tex = opengl_impl.screenTex(self.framebuffer.get(.host));
        defer gl.DeleteTextures(1, emu_tex[0..]);

        const out_tex = opengl_impl.outTex();
        defer gl.DeleteTextures(1, out_tex[0..]);

        const fbo_id = try opengl_impl.frameBuffer(out_tex[0]);
        defer gl.DeleteFramebuffers(1, fbo_id[0..]);

        const prog_id = try opengl_impl.program(); // Dynamic Shaders?
        defer gl.DeleteProgram(prog_id);

        var quit = std.atomic.Value(bool).init(false);
        var counter = try FrameCounter.start();

        const thread = try std.Thread.spawn(.{}, emu.run, .{ bp, &self.framebuffer, &self.audio, &quit, &counter });
        defer thread.join();

        try errify(c.SDL_ResumeAudioStreamDevice(self.audio.stream)); // Start Playback

        emu_loop: while (true) {
            if (quit.load(.monotonic)) break :emu_loop;

            var event: c.SDL_Event = undefined;

            while (c.SDL_PollEvent(&event)) {
                _ = zgui.backend.processEvent(&event);

                // TODO(paoda): Keybaord Inputs
                switch (event.type) {
                    c.SDL_EVENT_QUIT => break :emu_loop,
                    c.SDL_EVENT_KEY_DOWN => {
                        const ptr: *u16 = @ptrCast(@alignCast(bp.memory));
                        ptr.* |= key(event.key.scancode);
                    },
                    c.SDL_EVENT_KEY_UP => {
                        const ptr: *u16 = @ptrCast(@alignCast(bp.memory));
                        ptr.* &= ~key(event.key.scancode);
                    },
                    else => {},
                }
            }

            // Draw Bytepusher Screen to Texture
            {
                gl.BindFramebuffer(gl.FRAMEBUFFER, fbo_id[0]);
                defer gl.BindFramebuffer(gl.FRAMEBUFFER, 0);

                gl.Viewport(0, 0, bp_width, bp_height);
                opengl_impl.drawScreen(emu_tex[0], prog_id, vao_id[0], self.framebuffer.get(.host));
            }

            self.draw(out_tex[0], &counter);

            const size = zgui.io.getDisplaySize();
            gl.Viewport(0, 0, @intFromFloat(size[0]), @intFromFloat(size[1]));
            gl.ClearColor(0, 0, 0, 1.0);
            gl.Clear(gl.COLOR_BUFFER_BIT);

            zgui.backend.draw();

            try errify(c.SDL_GL_SwapWindow(self.window));
        }

        quit.store(true, .monotonic);
    }

    fn draw(_: *Gui, tex_id: c_uint, counter: *FrameCounter) void {
        zgui.backend.newFrame(win_width, win_height);

        {
            _ = zgui.begin("Screen", .{ .flags = .{ .no_resize = true } });
            defer zgui.end();

            zgui.image(.{ .tex_data = null, .tex_id = @enumFromInt(tex_id) }, .{ .w = bp_width * 2, .h = bp_height * 2 });
        }

        {
            _ = zgui.begin("Statistics", .{});
            defer zgui.end();

            zgui.text("FPS: {:0>3}", .{counter.lap()});
        }
    }
};

fn key(code: c_uint) u16 {
    return @byteSwap(switch (code) {
        c.SDL_SCANCODE_1 => 1 << 0x1,
        c.SDL_SCANCODE_2 => 1 << 0x2,
        c.SDL_SCANCODE_3 => 1 << 0x3,
        c.SDL_SCANCODE_4 => 1 << 0xC,

        c.SDL_SCANCODE_Q => 1 << 0x4,
        c.SDL_SCANCODE_W => 1 << 0x5,
        c.SDL_SCANCODE_E => 1 << 0x6,
        c.SDL_SCANCODE_R => 1 << 0xD,

        c.SDL_SCANCODE_A => 1 << 0x7,
        c.SDL_SCANCODE_S => 1 << 0x8,
        c.SDL_SCANCODE_D => 1 << 0x9,
        c.SDL_SCANCODE_F => 1 << 0xE,

        c.SDL_SCANCODE_Z => 1 << 0xA,
        c.SDL_SCANCODE_X => 1 << 0x0,
        c.SDL_SCANCODE_C => 1 << 0xB,
        c.SDL_SCANCODE_V => 1 << 0xF,
        else => @as(u16, 0),
    });
}

pub const FrameBuffer = struct {
    const buf_size = (bp_width * @sizeOf(u32)) * bp_height;

    buf: *[buf_size * 2]u8,
    current: u1,

    // TODO: rename
    const Destination = enum { guest, host };

    pub fn init(allocator: Allocator) !FrameBuffer {
        const buf = try allocator.alignedAlloc(u8, .of(u24), buf_size * 2);
        @memset(buf, 0);

        return .{
            .buf = buf[0 .. buf_size * 2],
            .current = 0,
        };
    }

    pub fn deinit(self: FrameBuffer, allocator: Allocator) void {
        allocator.destroy(self.buf);
    }

    pub fn swap(self: *FrameBuffer) void {
        self.current = ~self.current;
    }

    pub fn get(self: *const FrameBuffer, comptime dst: Destination) *[buf_size]u8 {
        const multiplicand: usize = if (dst == .guest) self.current else ~self.current;
        return self.buf[buf_size * multiplicand ..][0..buf_size];
    }
};

const opengl_impl = struct {
    fn drawScreen(tex_id: gl.uint, prog_id: gl.uint, vao_id: gl.uint, buf: []const u8) void {
        gl.BindTexture(gl.TEXTURE_2D, tex_id);
        defer gl.BindTexture(gl.TEXTURE_2D, 0);

        gl.TexSubImage2D(gl.TEXTURE_2D, 0, 0, 0, bp_width, bp_height, gl.RGBA, gl.UNSIGNED_INT_8_8_8_8, buf.ptr);

        // Bind VAO
        gl.BindVertexArray(vao_id);
        defer gl.BindVertexArray(0);

        // Use compiled frag + vertex shader
        gl.UseProgram(prog_id);
        defer gl.UseProgram(0);

        gl.DrawArrays(gl.TRIANGLE_STRIP, 0, 3);
    }

    fn program() !gl.uint {
        const vert_shader: [1][*]const u8 = .{@embedFile("shader/pixelbuf.vert")};
        const frag_shader: [1][*]const u8 = .{@embedFile("shader/pixelbuf.frag")};

        const vs = gl.CreateShader(gl.VERTEX_SHADER);
        defer gl.DeleteShader(vs);

        gl.ShaderSource(vs, 1, vert_shader[0..], null);
        gl.CompileShader(vs);

        if (!shader.didCompile(vs)) return error.VertexCompileError;

        const fs = gl.CreateShader(gl.FRAGMENT_SHADER);
        defer gl.DeleteShader(fs);

        gl.ShaderSource(fs, 1, frag_shader[0..], null);
        gl.CompileShader(fs);

        if (!shader.didCompile(fs)) return error.FragmentCompileError;

        const prog = gl.CreateProgram();
        gl.AttachShader(prog, vs);
        gl.AttachShader(prog, fs);
        gl.LinkProgram(prog);

        return prog;
    }

    fn vao() [1]gl.uint {
        var vao_id: [1]gl.uint = undefined;
        gl.GenVertexArrays(1, vao_id[0..]);

        return vao_id;
    }

    fn screenTex(buf: []const u8) [1]gl.uint {
        var tex_id: [1]gl.uint = undefined;
        gl.GenTextures(1, tex_id[0..]);

        gl.BindTexture(gl.TEXTURE_2D, tex_id[0]);
        defer gl.BindTexture(gl.TEXTURE_2D, 0);

        gl.TexParameteri(gl.TEXTURE_2D, gl.TEXTURE_MIN_FILTER, gl.NEAREST);
        gl.TexParameteri(gl.TEXTURE_2D, gl.TEXTURE_MAG_FILTER, gl.NEAREST);

        gl.TexImage2D(gl.TEXTURE_2D, 0, gl.RGBA, bp_width, bp_height, 0, gl.RGBA, gl.UNSIGNED_INT_8_8_8_8, buf.ptr);

        return tex_id;
    }

    fn outTex() [1]gl.uint {
        var tex_id: [1]gl.uint = undefined;
        gl.GenTextures(1, tex_id[0..]);

        gl.BindTexture(gl.TEXTURE_2D, tex_id[0]);
        defer gl.BindTexture(gl.TEXTURE_2D, 0);

        gl.TexParameteri(gl.TEXTURE_2D, gl.TEXTURE_MIN_FILTER, gl.NEAREST);
        gl.TexParameteri(gl.TEXTURE_2D, gl.TEXTURE_MAG_FILTER, gl.NEAREST);

        gl.TexImage2D(gl.TEXTURE_2D, 0, gl.RGBA, bp_width, bp_height, 0, gl.RGBA, gl.UNSIGNED_INT_8_8_8_8, null);

        return tex_id;
    }

    fn frameBuffer(tex_id: gl.uint) ![1]gl.uint {
        var fbo_id: [1]gl.uint = undefined;
        gl.GenFramebuffers(1, fbo_id[0..]);

        gl.BindFramebuffer(gl.FRAMEBUFFER, fbo_id[0]);
        defer gl.BindFramebuffer(gl.FRAMEBUFFER, 0);

        gl.FramebufferTexture(gl.FRAMEBUFFER, gl.COLOR_ATTACHMENT0, tex_id, 0);
        gl.DrawBuffers(1, &.{gl.COLOR_ATTACHMENT0});

        if (gl.CheckFramebufferStatus(gl.FRAMEBUFFER) != gl.FRAMEBUFFER_COMPLETE)
            return error.FrameBufferObejctInitFailed;

        return fbo_id;
    }

    const shader = struct {
        const log = std.log.scoped(.shader);

        fn didCompile(id: gl.uint) bool {
            var success: [1]gl.int = undefined;
            gl.GetShaderiv(id, gl.COMPILE_STATUS, success[0..]);

            if (success[0] == 0) err(id);

            return success[0] == 1;
        }

        fn err(id: gl.uint) void {
            const buf_len = 512;
            var error_msg: [buf_len]u8 = undefined;

            gl.GetShaderInfoLog(id, buf_len, null, &error_msg);
            log.err("{s}", .{std.mem.sliceTo(&error_msg, 0)});
        }
    };
};
