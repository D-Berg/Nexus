const std = @import("std");
const builtin = @import("builtin");
const Io = std.Io;
const log = std.log.scoped(.server);

const assert = std.debug.assert;

// pub fn shutdown(sig: c_int) callconv(.c) void {
//     std.debug.print("recieved signal: {d}, shutting down...\n", .{sig});
//     std.fs.deleteFileAbsolute(sock_path) catch {};
//     std.process.exit(0);
// }

var debug_allocator: std.heap.DebugAllocator(.{}) = .init;
pub var log_file: std.Io.File = undefined;

pub fn main() !void {
    log.info("server started", .{});
    defer log.info("server shutdown", .{});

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

    log_file = try Io.Dir.cwd().createFile(io, "log_file.txt", .{ .truncate = true });
    defer log_file.close(io);
    // try log_file.seekFromEnd(0);

    // server should print only to log_file
    // try std.posix.dup2(log_file.handle, std.posix.STDIN_FILENO);
    // try std.posix.dup2(log_file.handle, std.posix.STDERR_FILENO);
    // try std.posix.dup2(log_file.handle, std.posix.STDOUT_FILENO);

    // std.posix.sigaction(std.posix.SIG.INT, &.{
    //     .handler = .{ .handler = shutdown },
    //     .mask = 0,
    //     .flags = 0,
    // }, null);
    // std.posix.sigaction(std.posix.SIG.TERM, &.{
    //     .handler = .{ .handler = shutdown },
    //     .mask = 0,
    //     .flags = 0,
    // }, null);

    // const tmp = try std.fs.createFileAbsolute(sock_path, .{});
    // tmp.close();
    //
    const user_id = std.posix.getuid();

    var sock_path_buf: [std.posix.PATH_MAX]u8 = undefined;
    const sock_path = try std.fmt.bufPrint(&sock_path_buf, "/tmp/nxs-{d}/default", .{user_id});
    var addr = try Io.net.UnixAddress.init(sock_path);

    var io_server = try addr.listen(io, .{});
    defer io_server.deinit(io);

    log.debug("listeneing on {s}\n", .{addr.path});

    var server: Server = .{ .io_server = io_server };
    defer server.deinit(io, gpa);

    try server.run(io, gpa);
}

const Client = struct {
    stream: std.Io.net.Stream,

    const Id = enum(u32) {
        _,
        fn increment(self: *Id) void {
            const num: u32 = @intFromEnum(self.*);
            self.* = @enumFromInt(num + 1);
        }
    };
};

const MAX_CLIENTS = 100;
const Server = struct {
    io_server: std.Io.net.Server,
    clients_mutex: std.Io.Mutex = .init,
    clients: std.AutoArrayHashMapUnmanaged(Client.Id, Client) = .empty,
    next_client_id: Client.Id = @enumFromInt(0),

    pub fn deinit(self: *Server, io: Io, gpa: std.mem.Allocator) void {
        for (self.clients.values()) |client| {
            client.stream.close(io);
        }
        self.clients.deinit(gpa);
    }

    pub fn run(self: *Server, io: Io, gpa: std.mem.Allocator) !void {
        var accept_loop = try io.concurrent(acceptLoop, .{ self, io, gpa });
        defer accept_loop.cancel(io) catch {};

        while (true) {
            if (io.cancelRequested()) {
                // TODO: cleanup?
                break;
            }

            try io.sleep(.fromSeconds(1), .real);
        }
    }

    fn acceptLoop(self: *Server, io: Io, gpa: std.mem.Allocator) !void {
        while (!io.cancelRequested()) {
            const stream = try self.io_server.accept(io);
            errdefer stream.close(io);

            log.info("client connected", .{});

            {
                try self.clients_mutex.lock(io);
                defer self.clients_mutex.unlock(io);

                if (self.clients.count() <= MAX_CLIENTS) {
                    try self.clients.put(gpa, self.next_client_id, Client{ .stream = stream });
                    self.next_client_id.increment();
                } else {
                    log.warn("MAX_CLIENTS exceded, refusing connection", .{});
                    stream.close(io);
                }
            }
        }
    }
};
