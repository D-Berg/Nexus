const std = @import("std");
const builtin = @import("builtin");
const cli = @import("cli.zig");
const server = @import("server.zig");
const common = @import("common.zig");
const log = std.log.scoped(.client);

const Io = std.Io;

const assert = std.debug.assert;

const Allocator = std.mem.Allocator;

var debug_allocator: std.heap.DebugAllocator(.{}) = .init;
const sock_path = common.sock_path;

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
        .launch_server => {
            if (std.posix.access(sock_path, 0)) {
                std.debug.print("server exists, connecting\n", .{});
                try connectToServer(io);
            } else |err| {
                std.debug.print("failed to open socket file: {t}\n", .{err});
                switch (try std.posix.fork()) {
                    0 => {
                        _ = try std.posix.setsid();
                        try server.main();
                    },

                    else => |pid| {
                        std.debug.print("server is running on pid: {d}\n", .{pid});
                        try connectToServer(io);
                    },
                }
            }
        },
    }
}

fn connectToServer(io: Io) !void {
    std.debug.print("client: connecting to server\n", .{});

    try io.sleep(.fromSeconds(1), .real);

    var addr = try Io.net.UnixAddress.init(sock_path);

    const stream = try addr.connect(io);
    defer stream.close(io);

    log.debug("successfully connected", .{});
    var read_buf: [1024]u8 = undefined;
    var stream_reader = stream.reader(io, &read_buf);
    const in: *std.Io.Reader = &stream_reader.interface;

    var write_buf: [1024]u8 = undefined;
    var stream_writer = stream.writer(io, &write_buf);
    const out = &stream_writer.interface;

    // try out.print("hello from client\n", .{});
    // try out.flush();

    // if (try in.takeDelimiter('\n')) |resp| {
    //     std.debug.print("client: {s}\n", .{resp});
    // }
    var stdin_buf: [1024]u8 = undefined;
    var stdin_reader = std.fs.File.stdin().reader(io, &stdin_buf);
    const stdin = &stdin_reader.interface;

    var stdout_buf: [1024]u8 = undefined;
    var stdout_writer = std.fs.File.stdout().writer(&stdout_buf);
    const stdout = &stdout_writer.interface;

    log.debug("spawning async function...", .{});
    var f1 = io.async(readStdinToServer, .{ stdin, out });
    defer f1.cancel(io) catch |err| {
        log.err("f1 got canceled: {t}", .{err});
    };

    var f2 = io.async(recieveServerToStdout, .{ in, stdout });
    defer f1.cancel(io) catch |err| {
        log.err("f2 got canceled: {t}", .{err});
    };

    try f1.await(io);
    try f2.await(io);
}

// reads from stdin and writes to server
fn readStdinToServer(in: *std.Io.Reader, out: *std.Io.Writer) !void {
    log.debug("reading from stdin...", .{});
    var buf: [8192]u8 = undefined;
    var data: [1][]u8 = .{buf[0..]};
    while (in.readVec(&data)) |n| {
        log.debug("read {d} bytes from stdin", .{n});
        if (n == 0) continue;

        const message_len = std.mem.toBytes(@as(u32, @intCast(n)));
        // log.debug("message_len = '{s}'", .{message_len[0..message_len.len]});
        // log.debug("len = {d}", .{message_len.len});

        for (message_len) |b| {
            std.debug.print("{b} ", .{b});
        }
        std.debug.print("\n", .{});

        try out.print("{s}{s}", .{ message_len[0..], buf[0..n] });
        try out.flush();
    } else |err| return err;
}

fn recieveServerToStdout(in: *std.Io.Reader, out: *std.Io.Writer) !void {
    log.debug("waiting to recieve...", .{});
    while (in.stream(out, .unlimited)) |n| {
        _ = n;
        try out.flush();
    } else |err| return err;
}
