const std = @import("std");
const Tz = @import("tz.zig");

/// A file-backed logger with run-length deduplication and local timestamps.
///
/// Writes `[Level] : message (n)` lines to `fileOut`, resolved against
/// `workingDir`. Consecutive identical messages (same text AND level) are
/// collapsed into one line with an occurrence counter, flushed when a
/// different message arrives or on `end()`.
///
/// Timestamps are local time, resolved without libc: `TZ` env var (POSIX
/// spec or zone name), `/etc/localtime` TZif, falling back to UTC.
///
/// The Logger owns a private arena allocator — every formatted string and
/// all internal state lives and dies with it. There is exactly one cleanup
/// path: call `end()` once to flush pending output, close the file, and
/// free everything.
pub const Logger = struct {
    arena:          std.heap.ArenaAllocator,
    allocator:      std.mem.Allocator,
    ioInstance:     std.Io,
    workingDir:     std.Io.Dir,
    env:            std.process.Environ,
    fileOut:        []const u8,
    buf:            []u8,
    writer:         std.Io.File.Writer,
    logMode:        LogMode,
    ended:          bool = false,

    // === //
    lastFormattedLog: ?[]const u8 = null,
    lastFormattedLogType: ?LogTypes = null,
    lastTimestamp: ?[]const u8 = null,
    accumulator: u32 = 0,
    // === Options === //
    options:        LogOptions,
    // === //
    pub const buf_size: usize = 20480; // 4096 * 5 // enormous cuz why not
    // === //

    /// Whether to preserve existing file contents or start fresh.
    pub const LogMode = enum { Append, Overwrite };

    /// Message severity tag written at the start of each line.
    pub const LogTypes = enum { Log, Debug, Warning, Error };

    /// Creates a Logger writing to `fileOut` inside `workingDir`.
    ///
    /// `ioInstance` and `env` are used for file IO, the real-time clock,
    /// and timezone resolution. `options` tunes dedup and stderr mirroring
    /// (see `LogOptions`). The returned pointer is owned by the
    /// caller and MUST be released with `end()` — it is the only cleanup
    /// path (flushes, closes the file, frees the arena and the Logger
    /// itself). Safe to call `end()` from `errdefer`.
    pub fn init(
        ioInstance:     std.Io,
        environment:    std.process.Environ,
        workingDir:     std.Io.Dir,
        fileOut:        []const u8,
        mode:           LogMode,
        options:        LogOptions,
    ) !*Logger {
        const l = try std.heap.page_allocator.create(Logger);
        errdefer std.heap.page_allocator.destroy(l);

        l.* = Logger {
            .arena          = std.heap.ArenaAllocator.init(std.heap.page_allocator),
            // SAFETY: Provided just lines later.
            .allocator      = undefined,
            .ioInstance     = ioInstance,
            .env            = environment,
            .workingDir     = workingDir,
            .options        = options,
            // SAFETY: Provided later
            .fileOut        = undefined,
            .logMode        = mode,
            // SAFETY: Provided later.
            .buf            = undefined,
            // SAFETY: Provided later.
            .writer         = undefined,
        };
        errdefer l.arena.deinit();

        l.allocator = l.arena.allocator();
        l.buf = try l.allocator.alloc(u8, Logger.buf_size);
        l.fileOut = try l.allocator.dupe(u8, fileOut);

        try l.initWriter();

        return l;
    }

    /// Queues a log line. The message is NOT written immediately — it is
    /// held as "pending" so consecutive duplicates can be counted. The
    /// pending line is flushed when a different message arrives or when
    /// `end()` is called.
    ///
    /// `fmt`/`args` behave exactly like `std.fmt` — comptime format string,
    /// tuple of arguments.
    pub fn Log(self: *Logger, comptime fmt: []const u8, args: anytype, logType: LogTypes) !void {
        if (self.ended) return error.LoggerEnded;

        const formatContent = try self.format(fmt, args);

        // live mirror: every call hits stderr immediately, un-deduped
        if (self.options.mirrorToStdErr and !self.options.mirror_DoDedup) {
            const line = try self.format("{s} : [{s}] : {s} \n",
                .{ logTypeToStr(logType), try self.captureTime(), formatContent });
            try self.mirror(line);
        }

        if (self.options.doDedup) {
            // fresh, set, accumulate, return
            if (self.lastFormattedLog == null) {
                self.lastFormattedLog = formatContent;
                self.lastFormattedLogType = logType;
                self.lastTimestamp = try self.captureTime();
                self.accumulator += 1;
                return;
            }

            // Duplicate, accumulate return;
            if (strCompare(self.lastFormattedLog.?, formatContent) and self.lastFormattedLogType == logType) {
                self.accumulator += 1;
                return;
            }
        } else {
            const result = try std.fmt.allocPrint(self.allocator, "{s} : [{s}] : {s} \n",
                .{ logTypeToStr(logType), try self.captureTime(), formatContent }
            );
            try self.write(result);
            return;
        }

        // unique, flush lastFormattedLog, set the new
        const result = try self.determineResultingLog();

        if (self.options.doDedup) {
            self.lastFormattedLog = formatContent;
            self.lastFormattedLogType = logType;
            self.lastTimestamp = try self.captureTime();
            self.accumulator = 1;
        }

        try self.write(result);
    }

    /// Flushes the pending message (if any), writes the end marker,
    /// closes the file, and frees all memory owned by the Logger.
    ///
    /// After this call the Logger pointer is dangling, NEVER use it again.
    /// I should really prevent this somehow.
    /// Calling `end()` more than once is a no-op.
    pub fn end(self: *Logger) !void {
        if (self.ended) return;
        self.ended = true;

        if (self.lastFormattedLog != null and self.options.doDedup) {
            const res = try self.determineResultingLog();
            // Write
            try self.write(res);
        }

        try self.writeMarker("[End of Log] \n");

        try self.writer.flush();
        try self.writer.end(); // marks it done, its the end of the road for you..
        self.writer.file.close(self.ioInstance); // off you go my sweet log

        self.arena.deinit();
        std.heap.page_allocator.destroy(self); // kill myself :,( sorry.. must be done
    }

    fn captureTime(self: *Logger) ![]const u8 {
        const tb = try self.allocator.alloc(u8, 32);
        return self.getTime(tb);
    }

    fn getTime(self: *Logger, buf: []u8) []const u8 {
        const stamp = std.Io.Clock.real.now(self.ioInstance);
        const utc_secs: i64 = @intCast(@divTrunc(stamp.nanoseconds, 1_000_000_000));

        const offset = Tz.offsetForUTC(
            self.ioInstance,
            self.allocator,
            self.env,
            utc_secs
        );

        const local = utc_secs + offset;
        const sod = @mod(local, 86400);
        const H24 = @divTrunc(sod, 3600);
        const M = @mod(@divTrunc(sod, 60), 60);
        const S = @mod(sod, 60);
        const h12: i64 = @mod(H24 + 11, 12) + 1;
        const suffix: []const u8 = if (H24 >= 12) "PM" else "AM";

        return std.fmt.bufPrint(buf, "{d:0>2}:{d:0>2}:{d:0>2} {s}", .{
            @as(u64, @intCast(h12)),
            @as(u64, @intCast(M)),
            @as(u64, @intCast(S)),
            suffix,
        }) catch "??:??:??";
    }

    fn determineResultingLog(self: *Logger) ![]const u8 {
        const time = self.lastTimestamp orelse "??:??:??";

        if (self.accumulator == 1 and self.options.doDedup) {
            return try self.format("{s} : [{s}] : {s} \n",
                .{
                    logTypeToStr(self.lastFormattedLogType.?),
                    time,
                    self.lastFormattedLog.?
                }
            );
        } else {
            return try self.format("{s} : [{s}] : {s} ({d}) \n",
                .{
                    logTypeToStr(self.lastFormattedLogType.?),
                    time,
                    self.lastFormattedLog.?,
                    self.accumulator - 1, // for 2 duplicates onward since base val of 1
                }
            );
        }
    }

    fn write(self: *Logger, content: []const u8) !void {
        try self.writer.interface.writeAll(content);
        try self.writer.flush();
        // parity mirror: only deduped/flushed lines reach stderr
        if (self.options.mirror_DoDedup) try self.mirror(content);
    }

    /// Markers (start/end of log) always mirror when enabled, regardless
    /// of mirror_Dedup — they are single events, not dedup candidates.
    fn writeMarker(self: *Logger, content: []const u8) !void {
        try self.writer.interface.writeAll(content);
        try self.writer.flush();
        try self.mirror(content);
    }

    fn mirror(self: *Logger, content: []const u8) !void {
        if (!self.options.mirrorToStdErr) return;
        try std.Io.File.stderr().writeStreamingAll(self.ioInstance, content);
    }

    fn format(self: *Logger, comptime fmt: []const u8, args: anytype) ![]const u8 {
        return try std.fmt.allocPrint(self.allocator, fmt, args);
    }

    fn initWriter(self: *Logger) !void {
        const file: std.Io.File = switch (self.logMode) {
            // createFile truncates existing files to length 0 by default
            .Overwrite => try self.workingDir.createFile(
                self.ioInstance,
                self.fileOut,
                .{
                    .lock = .exclusive,
                    .read = true,
                },
            ),
            .Append => self.workingDir.openFile(
                self.ioInstance,
                self.fileOut,
                .{
                    .lock = .exclusive,
                    .mode = .read_write,
                },
            ) catch |err| switch (err) {
                error.FileNotFound => try self.workingDir.createFile(
                    self.ioInstance,
                    self.fileOut,
                    .{
                        .lock = .exclusive,
                        .read = true,
                        .truncate = false,
                    },
                ),
                else => return err,
            },
        };

        self.writer = file.writer(self.ioInstance, self.buf);

        if (self.logMode == .Append) {
            const size = (try file.stat(self.ioInstance)).size;
            try self.writer.seekTo(size); // jump cursor to EOF
        }

        try self.writeHeader();
    }

    fn writeHeader(self: *Logger) !void {
        const formatted = try self.format(
            "[ Start of logging : {s} ] \n",
            .{
                self.getTime(
                    try self.allocator.alloc(u8, 128)
                )
            }
        );

        try self.writeMarker(formatted);
    }

    fn logTypeToStr(logType: LogTypes) []const u8 {
        return switch (logType) {
            LogTypes.Log        => "[  Log     ]",
            LogTypes.Debug      => "[  Debug   ]",
            LogTypes.Warning    => "[  Warning ]",
            LogTypes.Error      => "[  Error   ]",
        };
    }

    fn strCompare(a: []const u8, b: []const u8) bool {
        return std.mem.eql(u8, a, b);
    }

    /// Level-specific logging niceties that shorten `logger.Log(fmt, args, .Level)`
    /// to `self.log(...)` / `self.debug(...)` / `self.warn(...)` / `self.err(...)`.
    ///
    /// Opt-in per struct — alias each method you want into the struct's
    /// namespace. The struct MUST have a field named exactly `logger` of
    /// type `*Logger`; `self: anytype` resolves `.logger` per-instantiation
    /// and fails to compile if it's missing.
    ///
    /// (Zig removed `usingnamespace`, so per-decl aliasing is the mixin
    /// mechanism — hence the four `pub const` lines.)
    ///
    /// usage does fuck up zls a bit tho, my lazy ass can work wit it tho.
    pub const LogMixin = struct {
        pub fn log(
            self: anytype,
            comptime fmt: []const u8,
            args: anytype,
        ) !void {
            try self.logger.Log(fmt, args, .Log);
        }
        pub fn debug(
            self: anytype,
            comptime fmt: []const u8,
            args: anytype,
        ) !void {
            try self.logger.Log(fmt, args, .Debug);
        }
        pub fn warn(
            self: anytype,
            comptime fmt: []const u8,
            args: anytype,
        ) !void {
            try self.logger.Log(fmt, args, .Warning);
        }
        pub fn err(
            self: anytype,
            comptime fmt: []const u8,
            args: anytype,
        ) !void {
            try self.logger.Log(fmt, args, .Error);
        }
    };

    /// Per-logger behavior toggles, passed to `init`.
    pub const LogOptions = struct {
        /// Run-length dedup: consecutive identical messages (same text AND
        /// level) are held as "pending" and collapsed into one line with a
        /// "(n)" suffix counting the duplicates. The line keeps the
        /// timestamp of the first occurrence and is flushed when a
        /// different message arrives or on `end()`. `n` = duplicates BEYOND
        /// the first, so 3 total prints `(2)`.
        doDedup: bool = true,

        /// Mirror output to stderr.
        mirrorToStdErr: bool = false,

        /// Only meaningful with `mirrorToStdErr`. true = stderr matches the
        /// file exactly (collapsed dedup lines appear once, at flush time).
        /// false = stderr gets a live copy of every `Log()` call as it
        /// happens, un-deduped.
        mirror_DoDedup: bool = false,
    };
};
