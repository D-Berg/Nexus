const std = @import("std");
const builtin = @import("builtin");
const Io = std.Io;
const log = std.log.scoped(.server);
const Pty = @import("Pty.zig");
const root = @import("root");
const util = @import("util.zig");
const Allocator = std.mem.Allocator;
const EnumId = util.EnumId;

const assert = std.debug.assert;

// pub fn shutdown(sig: c_int) callconv(.c) void {
//     std.debug.print("recieved signal: {d}, shutting down...\n", .{sig});
//     std.fs.deleteFileAbsolute(sock_path) catch {};
//     std.process.exit(0);
// }

var debug_allocator: std.heap.DebugAllocator(.{}) = .init;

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

    var threaded: Io.Threaded = .init(gpa, .{});
    defer threaded.deinit();

    const io = threaded.io();

    const log_file = try Io.Dir.cwd().createFile(io, "server.log", .{
        .truncate = true,
        .lock = .shared,
    });
    defer log_file.close(io);

    try std.posix.dup2(log_file.handle, std.posix.STDERR_FILENO);

    log.info("server started", .{});
    defer log.info("server shutdown", .{});

    const user_id = std.posix.getuid();

    var sock_path_buf: [std.posix.PATH_MAX]u8 = undefined;
    const sock_path = try std.fmt.bufPrint(&sock_path_buf, "/tmp/nxs-{d}/default", .{user_id});
    var addr = try Io.net.UnixAddress.init(sock_path);

    var io_server = try addr.listen(io, .{});
    defer io_server.deinit(io);

    log.debug("listeneing on {s}\n", .{addr.path});

    var server: Server = try .init(gpa, io_server);
    defer server.deinit(io, gpa);

    try server.run(io, gpa);
}

const Client = struct {
    /// unix stream
    stream: std.Io.net.Stream,
    group: Io.Group = .init,

    const Id = EnumId(u32);
};

// TODO: tweak with build options maybe
const MAX_CLIENTS = 100;
const MAX_EVENT_QUEUE_COUNT = 1000;
const MAX_SESSIONS = 150;
const MAX_PANES = 150;
const MAX_WINDOWS = 150;

const Session = struct {
    const Id = EnumId(u32);
};

const Event = union(enum) {
    accept: std.Io.net.Stream,
    client_closed: Client.Id,
    message: []const u8,
};

const EventQueue = *Io.Queue(Event);

const Window = struct {
    const Id = EnumId(u32);
};

const Pane = struct {
    // TODO: add ghostty terminal, handles scrollback
    child: Child,
    group: Io.Group = .init,

    const Id = EnumId(u32);

    pub fn init(io: Io, gpa: Allocator, argv: []const []const u8) !Pane {
        const child = try Child.spawn(io, gpa, argv);
        _ = child;
    }

    pub fn deinit(self: *Pane, io: Io) void {
        self.child.kill(io);
        self.group.cancel(io);
    }
};

const Server = struct {
    io_server: std.Io.net.Server,

    clients_mutex: std.Io.Mutex = .init,
    clients: std.AutoArrayHashMapUnmanaged(Client.Id, Client) = .empty,
    next_client_id: Client.Id = .zero,

    sessions: std.AutoArrayHashMapUnmanaged(Session.Id, Session) = .empty,
    next_session_id: Session.Id = .zero,

    windows: std.AutoArrayHashMapUnmanaged(Window.Id, Window) = .empty,
    next_window_id: Window.Id = .zero,

    panes: std.AutoArrayHashMapUnmanaged(Pane.Id, Pane) = .empty,
    next_pane_id: Pane.Id = .zero,

    pub fn init(gpa: Allocator, io_server: Io.net.Server) !Server {
        var server: Server = .{ .io_server = io_server };
        try server.clients.ensureTotalCapacity(gpa, MAX_CLIENTS);
        try server.sessions.ensureTotalCapacity(gpa, MAX_SESSIONS);
        try server.windows.ensureUnusedCapacity(gpa, MAX_WINDOWS);
        try server.panes.ensureUnusedCapacity(gpa, MAX_PANES);
        return server;
    }

    pub fn deinit(self: *Server, io: Io, gpa: std.mem.Allocator) void {
        for (self.clients.values()) |client| {
            client.stream.close(io);
        }
        self.clients.deinit(gpa);

        // TODO: CLEANUP RESOURCES,
    }

    pub fn run(self: *Server, io: Io, gpa: std.mem.Allocator) !void {
        var event_queue_buf: [MAX_EVENT_QUEUE_COUNT]Event = undefined;
        var event_queue: Io.Queue(Event) = .init(&event_queue_buf);

        var accept_loop = try io.concurrent(acceptLoop, .{ self, io, &event_queue });
        defer accept_loop.cancel(io) catch {};

        while (event_queue.getOne(io)) |event| switch (event) {
            .accept => |stream| try self.acceptClient(io, gpa, &event_queue, stream),
            .client_closed => |id| try self.closeClient(io, id),
            .message => {},
        } else |err| return err;
    }

    fn acceptLoop(self: *Server, io: Io, event_queue: EventQueue) !void {
        while (true) {
            const stream = try self.io_server.accept(io);
            errdefer stream.close(io);

            // log.debug("revieved stream, creating accept event", .{});

            try event_queue.putOne(io, .{ .accept = stream });
        }
    }

    /// Accept client and launch read/write loop accepting messages
    fn acceptClient(
        self: *Server,
        io: Io,
        gpa: Allocator,
        event_queue: EventQueue,
        stream: Io.net.Stream,
    ) !void {
        try self.clients_mutex.lock(io);
        defer self.clients_mutex.unlock(io);

        const client_count = self.clients.count();
        log.debug("client count = {d}", .{client_count});
        if (client_count < MAX_CLIENTS) {
            const gop = self.clients.getOrPutAssumeCapacity(self.next_client_id);
            assert(!gop.found_existing);
            gop.value_ptr.* = .{
                .stream = stream,
                .group = .init,
            };
            gop.value_ptr.group.concurrent(io, readMessageLoop, .{
                io, gpa, self, self.next_client_id, event_queue,
            }) catch |err| {
                log.err("client({d}): failed to spawn readMessageLoop: {t}", .{ self.next_client_id, err });
                gop.value_ptr.stream.close(io);
                assert(self.clients.fetchSwapRemove(self.next_client_id) != null);
                return err;
            };

            self.next_client_id.increment();
        } else {
            log.warn("MAX_CLIENTS exceded, refusing connection", .{});
            stream.close(io);
        }
    }

    fn closeClient(self: *Server, io: Io, client_id: Client.Id) !void {
        log.info("client({d}) closing...", .{client_id});
        try self.clients_mutex.lock(io);
        defer self.clients_mutex.unlock(io);

        const kv = self.clients.fetchSwapRemove(client_id) orelse {
            log.info("client({d}) already closed", .{client_id});
            return;
        };
        var client = kv.value;
        client.group.cancel(io);
        client.stream.close(io);
        log.info("client({d}) closed", .{client_id});
    }
};

fn readMessageLoop(
    io: Io,
    gpa: std.mem.Allocator,
    server: *Server,
    client_id: Client.Id,
    event_queue: EventQueue,
) void {
    // defer log.debug("client({d}) finished readMessageLoop", .{client_id});
    var arena_impl: std.heap.ArenaAllocator = .init(gpa);
    defer arena_impl.deinit();

    const arena = arena_impl.allocator();
    _ = arena;

    var client_stream: std.Io.net.Stream = undefined;
    {
        server.clients_mutex.lock(io) catch {
            // log.err("client({d}): Failed to lock server clients mutex", .{client_id});
            return;
        };
        defer server.clients_mutex.unlock(io);
        const client = server.clients.get(client_id) orelse {
            return;
        };
        client_stream = client.stream;
    }
    var read_buf: [4096]u8 = undefined;
    var reader = client_stream.reader(io, &read_buf);
    const in: *Io.Reader = &reader.interface;

    var buf: [4096]u8 = undefined;
    var data = [1][]u8{buf[0..]};

    while (true) {
        const n = in.readVec(&data) catch {
            event_queue.putOne(io, .{ .client_closed = client_id }) catch {};
            return;
        };
        _ = n;

        // log.debug("client({d}): message[{d}, '{s}']", .{ client_id, n, buf[0..n] });
    }
}

// TODO: update with regards to io
pub const Child = struct {
    pid: std.posix.pid_t,
    pty: Pty,

    pub fn spawn(io: Io, gpa: std.mem.Allocator, argv: []const []const u8) !Child {
        const pty = try Pty.open(io);
        errdefer {
            pty.master.close(io);
            pty.slave.close(io);
        }

        var arena_allocator = std.heap.ArenaAllocator.init(gpa);
        defer arena_allocator.deinit();
        const arena = arena_allocator.allocator();

        const argv_buf = try arena.allocSentinel(?[*:0]const u8, argv.len, null);
        for (argv, 0..) |arg, i| argv_buf[i] = (try arena.dupeZ(u8, arg)).ptr;

        const prog_fileno = 3;
        comptime assert(@max(
            std.posix.STDIN_FILENO,
            std.posix.STDOUT_FILENO,
            std.posix.STDERR_FILENO,
        ) + 1 == prog_fileno);

        const envp: [*:null]const ?[*:0]const u8 = m: {
            const prog_fd = 3;
            if (builtin.link_libc) {
                break :m (try std.process.createEnvironFromExisting(arena, std.c.environ, .{
                    .zig_progress_fd = prog_fd,
                })).ptr;
            } else if (builtin.output_mode == .Exe) {
                // Then we have Zig start code and this works.
                // TODO type-safety for null-termination of `os.environ`.
                break :m (try std.process.createEnvironFromExisting(arena, @ptrCast(std.os.environ.ptr), .{
                    .zig_progress_fd = prog_fd,
                })).ptr;
            } else {
                // TODO come up with a solution for this.
                @panic("missing std lib enhancement: ChildProcess implementation has no way to collect the environment variables to forward to the child process");
            }
        };

        const pid = try std.posix.fork();
        switch (pid) {
            0 => {
                // child
                try std.posix.dup2(pty.slave.handle, std.posix.STDIN_FILENO);
                try std.posix.dup2(pty.slave.handle, std.posix.STDOUT_FILENO);
                try std.posix.dup2(pty.slave.handle, std.posix.STDERR_FILENO);

                std.posix.execvpeZ_expandArg0(.no_expand, argv_buf.ptr[0].?, argv_buf.ptr, envp) catch {
                    std.process.exit(1);
                };
            },
            else => {
                return Child{ .pid = pid, .pty = pty };
            },
        }
    }

    pub fn kill(self: Child, io: Io) void {
        std.posix.kill(self.pid, .KILL) catch {};
        self.pty.close(io);
    }
};
