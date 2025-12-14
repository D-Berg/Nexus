//! https://github.com/msgpack/msgpack/blob/master/spec.md
//!

const std = @import("std");
const Io = std.Io;
const Allocator = std.mem.Allocator;
// std.zon.stringify.serialize(val: anytype, options: SerializeOptions, writer: *Writer)

pub const Diagnostic = struct {
    state: std.heap.ArenaAllocator.State,
    pub fn init(gpa: Allocator) Diagnostic {
        return .{
            .state = std.heap.ArenaAllocator.init(gpa).state,
        };
    }

    pub fn deinit(self: *Diagnostic, gpa: Allocator) void {
        var arena_impl: std.heap.ArenaAllocator = self.state.promote(gpa);
        arena_impl.deinit();
    }
};

pub fn parseFromSlice(comptime T: type, slice: []const u8) !T {
    _ = slice;
    @panic("TODO");
}
pub fn parseFromStream(comptime T: type, in: *Io.Reader) !T {
    _ = in;
    @panic("TODO");
}
