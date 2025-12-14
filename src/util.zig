/// Typesafe creation of and identifier for programming without
/// pointers.
pub fn EnumId(comptime T: type) type {
    return enum(T) {
        const Self = @This();
        zero = 0,
        _,
        pub inline fn increment(self: *Self) void {
            const num: u32 = @intFromEnum(self.*);
            self.* = @enumFromInt(num + 1);
        }
    };
}
