const std = @import("std");
const log = std.log.scoped(.client);
const Io = std.Io;
const Allocator = std.mem.Allocator;
const root = @import("root");

pub fn run(io: Io, gpa: Allocator, sock_path: []const u8) !void {
    _ = gpa;

    const log_file = try Io.Dir.cwd().createFile(io, "client.log", .{
        .truncate = true,
        .lock = .shared,
    });
    defer log_file.close(io);

    try std.posix.dup2(log_file.handle, std.posix.STDERR_FILENO);

    try connectToServer(io, sock_path);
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
    const out: *Io.Writer = &stream_writer.interface;

    try out.print("hello from client\n", .{});
    try out.flush();
}
