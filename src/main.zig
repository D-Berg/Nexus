const std = @import("std");
const builtin = @import("builtin");
const cli = @import("cli.zig");
const server = @import("server.zig");
const log = std.log.scoped(.client);

const Io = std.Io;

const assert = std.debug.assert;

const Allocator = std.mem.Allocator;

var debug_allocator: std.heap.DebugAllocator(.{}) = .init;

// const ghostty_vt = @import("ghostty-vt");

pub fn main() !void {
    const gpa, const is_debug = gpa: {
        break :gpa switch (builtin.mode) {
            .Debug, .ReleaseSafe => .{ debug_allocator.allocator(), true },
            .ReleaseFast, .ReleaseSmall => .{ std.heap.smp_allocator, false },
        };
    };
    defer if (is_debug) {
        const check = debug_allocator.deinit();
        assert(check == .ok);
    };

    var threaded: Io.Threaded = .init(gpa);
    defer threaded.deinit();

    const io = threaded.io();

    const args = try std.process.argsAlloc(gpa);
    defer std.process.argsFree(gpa, args);

    var diag: cli.Diagnostics = .init(gpa);
    defer diag.deinit();

    const cmd = cli.parse(args, &diag) catch |err| {
        var stderr_buf: [1024]u8 = undefined;
        var stderr_w = std.fs.File.stderr().writer(&stderr_buf);
        const stderr: *Io.Writer = &stderr_w.interface;

        if (diag.err_messages.items.len > 0) {
            for (diag.err_messages.items) |message| {
                try stderr.print("error: {s}\n", .{message});
            }
        } else return err;
        try stderr.flush();
        try std.process.exit(1);
    };
    switch (cmd) {
        .version => |version| {
            var stdout_buf: [64]u8 = undefined;
            var stdout_w = std.fs.File.stdout().writer(&stdout_buf);
            const stdout: *Io.Writer = &stdout_w.interface;

            try stdout.print("{s}\n", .{version});
            try stdout.flush();
        },
        .launch_server => {
            const uid = std.posix.getuid();
            var sock_path_buf: [std.posix.PATH_MAX]u8 = undefined;
            const sock_path = try std.fmt.bufPrint(&sock_path_buf, "/tmp/nxs-{d}/default", .{uid});
            try Io.Dir.cwd().makePath(io, sock_path[0..std.mem.findScalarLast(u8, sock_path, '/').?]);

            if (Io.Dir.cwd().access(io, sock_path, .{
                .execute = false,
                .read = false,
                .write = false,
                .follow_symlinks = false,
            })) {
                std.debug.print("server exists, connecting\n", .{});
                try connectToServer(io, sock_path);
            } else |_| {
                switch (try std.posix.fork()) {
                    0 => {
                        _ = try std.posix.setsid();
                        try server.main();
                    },

                    else => |pid| {
                        std.debug.print("server is running on pid: {d}\n", .{pid});
                        try connectToServer(io, sock_path);
                    },
                }
            }
        },
    }
}

fn connectToServer(io: Io, sock_path: []const u8) !void {
    std.debug.print("client: connecting to server\n", .{});

    var addr = try Io.net.UnixAddress.init(sock_path);
    const stream = get_steam: {
        const max_retries = 3;
        var retries: usize = 0;

        var last_err: anyerror = error.Unknown;
        while (retries < max_retries) {
            if (addr.connect(io)) |stream| {
                break :get_steam stream;
            } else |err| {
                last_err = err;
                try io.sleep(.fromMilliseconds(500), .real);
            }
            retries += 1;
        }

        return last_err;
    };
    defer stream.close(io);

    log.debug("successfully connected", .{});

    var write_buf: [1024]u8 = undefined;
    var stream_writer = stream.writer(io, &write_buf);
    const out = &stream_writer.interface;

    try out.print("hello from client\n", .{});
    try out.flush();
}
