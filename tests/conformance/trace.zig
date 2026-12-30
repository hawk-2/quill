const q = @import("quilldoc");

pub const Trace = struct {
    data: []const u8,
    requests: usize = 0,
    transferred: usize = 0,
    fault: enum { none, short, changed } = .none,

    pub fn source(self: *Trace) q.reader.Source {
        return .{ .context = self, .size = self.data.len, .readFn = fetch };
    }

    fn fetch(ctx: *const anyopaque, offset: u64, dst: []u8) q.reader.Source.Error!usize {
        const self: *Trace = @ptrCast(@alignCast(@constCast(ctx)));
        self.requests += 1;
        switch (self.fault) {
            .short => return dst.len - 1,
            .changed => return error.RevisionChanged,
            .none => {},
        }
        try q.reader.Source.bytes(self.data).read(offset, dst);
        self.transferred += dst.len;
        return dst.len;
    }
};
