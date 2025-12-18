const std = @import("std");
const log = std.log.scoped(.client);
const Io = std.Io;
const Allocator = std.mem.Allocator;
const root = @import("root");

const Event = union(enum) {
    user_input: UserInput,
    exit,
    const UserInput = struct {
        buf: [64]u8 = undefined,
        len: usize = 0,
    };
};

pub fn run(io: Io, gpa: Allocator, sock_path: []const u8) !void {
    _ = gpa;

    const log_file = try Io.Dir.cwd().createFile(io, "client.log", .{
        .truncate = true,
        .lock = .shared,
    });
    defer log_file.close(io);

    try std.posix.dup2(log_file.handle, std.posix.STDERR_FILENO);

    var stdout_buf: [8192]u8 = undefined;
    // TODO: Wait for std-io fs to land
    var stdout_w = std.fs.File.stdout().writer(&stdout_buf);
    const stdout: *Io.Writer = &stdout_w.interface;
    _ = stdout;

    var stdin_buf: [8192]u8 = undefined;
    var stdin_r = Io.File.stdout().reader(io, &stdin_buf);
    const stdin: *Io.Reader = &stdin_r.interface;

    const stream = try connectToServer(io, sock_path, 3);

    var stream_write_buf: [8192]u8 = undefined;
    var stream_w = stream.writer(io, &stream_write_buf);
    const server_out: *Io.Writer = &stream_w.interface;

    var stream_read_buf: [8192]u8 = undefined;
    var stream_r = stream.reader(io, &stream_read_buf);
    const server_in: *Io.Reader = &stream_r.interface;
    _ = server_in;

    var event_queue_buf: [1024]Event = undefined;
    var event_queue: Io.Queue(Event) = .init(&event_queue_buf);

    var read_stdin_loop = try io.concurrent(readFromStdinLoop, .{ io, stdin, &event_queue });
    defer read_stdin_loop.cancel(io) catch {};

    while (event_queue.getOne(io)) |event| switch (event) {
        .user_input => |user_input| {
            const data: []const u8 = user_input.buf[0..user_input.len];

            // TODO: Encode messagepack
            try server_out.print("{s}", .{data});
            try server_out.flush();
        },
        .exit => return,
    } else |_| {}
}

fn connectToServer(io: Io, sock_path: []const u8, max_retries: usize) !Io.net.Stream {
    std.debug.print("client: connecting to server\n", .{});

    var addr = try Io.net.UnixAddress.init(sock_path);
    const stream = get_steam: {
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

    return stream;
}

fn readFromStdinLoop(io: Io, in: *Io.Reader, event_queue: *Io.Queue(Event)) !void {
    var buf: [4096]u8 = undefined;
    var data: [1][]u8 = .{&buf};
    while (in.readVec(&data)) |n| {
        switch (n) {
            0 => {
                log.debug("read 0 bytes from stdin", .{});
            },
            else => {
                var i: usize = 0;
                while (i < n) {
                    var user_input: Event.UserInput = .{};
                    const chunk_size = @min(n - i, user_input.buf.len);
                    user_input.len = chunk_size;

                    @memcpy(user_input.buf[0..chunk_size], buf[i..][0..chunk_size]);

                    try event_queue.putOne(io, .{ .user_input = user_input });

                    i += chunk_size;
                }
            },
        }
    } else |_| {
        // TODO: handle closed stdin
    }
}
