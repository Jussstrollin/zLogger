const std = @import("std");
const Logger = @import("logger").Logger;

// Demo: a subsystem that stores a *Logger and opts into LogMixin.
// `pub const Log = Logger.LogMixin.Log;` aliases the mixin method into this
// struct's namespace, so inside methods you can write self.Log(...) instead
// of self.logger.Log(...). It is OPT-IN per struct — nothing is forced on
// you, and any struct WITHOUT a `logger: *Logger` field that aliases
// it in will fail to compile (that's the point).
pub const FakeSubsystem = struct {
    pub const Log = Logger.LogMixin.Log;

    logger: *Logger,
    hp: u32 = 100,

    fn takeDamage(self: *FakeSubsystem, amount: u32) !void {
        self.hp -|= amount;
        if (self.hp == 0) {
            try self.Log("Subsystem died!", .{}, .Error);
        } else {
            try self.Log("Subsystem took {d} damage, {d} hp left", .{ amount, self.hp }, .Warning);
        }
    }
};

pub fn main(init: std.process.Init) !void {
    // a logger that appends to a file.
    const A_logger = try Logger.init(
        init.io,
        init.minimal.environ,
        std.Io.Dir.cwd(),
        "A_Latest.log",
        .Append
    );
    // a logger that overwrites what was on the file
    const O_logger = try Logger.init(
        init.io,
        init.minimal.environ,
        std.Io.Dir.cwd(),
        "O_Latest.log",
        .Overwrite
    );

    errdefer A_logger.end() catch {};
    errdefer O_logger.end() catch {};

    try A_logger.Log("Im an Append Logger!", .{}, .Log);
    try A_logger.Log("Each time you run me, we two should double!", .{}, .Log);

    try A_logger.Log("Im duplicated 3 times!", .{}, .Log);
    try A_logger.Log("Im duplicated 3 times!", .{}, .Log);
    try A_logger.Log("Im duplicated 3 times!", .{}, .Log);

    try A_logger.Log("Im a Debug Log!", .{}, .Debug);
    try A_logger.Log("Im a Warning Log!", .{}, .Warning);
    try A_logger.Log("Im an Error Log!", .{}, .Error);

    try O_logger.Log("Im an OverWrite Logger! there shall only be 1 me no matter how many times you execute!", .{}, .Log);

    // LogMixin demo — same logger, but the subsystem calls self.Log(...)
    var sub = FakeSubsystem{ .logger = A_logger };
    try sub.takeDamage(30);
    try sub.takeDamage(30);
    try sub.takeDamage(50); // this one kills it -> Error line

    try A_logger.end();
    try O_logger.end();
    return;
}
