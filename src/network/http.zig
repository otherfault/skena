const std = @import("std");

pub const Header = struct {
    name: []u8,
    value: []u8,
};

pub const RequestOptions = struct {
    url: []const u8,
    method: []const u8 = "GET",
    headers: []const std.http.Header = &.{},
    body: ?[]const u8 = null,
    max_response_bytes: usize = 16 * 1024 * 1024,
};

pub const ResponseData = struct {
    status: u16 = 0,
    status_text: []const u8 = "",
    headers: []Header = &.{},
    body: []u8 = &.{},
    error_message: ?[]u8 = null,

    pub fn deinit(self: *ResponseData, allocator: std.mem.Allocator) void {
        for (self.headers) |h| {
            allocator.free(h.name);
            allocator.free(h.value);
        }
        if (self.headers.len > 0) {
            allocator.free(self.headers);
        }
        if (self.body.len > 0) {
            allocator.free(self.body);
        }
        if (self.error_message) |msg| {
            allocator.free(msg);
        }
        self.* = .{};
    }
};

fn parseMethod(m: []const u8) ?std.http.Method {
    if (std.ascii.eqlIgnoreCase(m, "GET")) return .GET;
    if (std.ascii.eqlIgnoreCase(m, "POST")) return .POST;
    if (std.ascii.eqlIgnoreCase(m, "PUT")) return .PUT;
    if (std.ascii.eqlIgnoreCase(m, "PATCH")) return .PATCH;
    if (std.ascii.eqlIgnoreCase(m, "DELETE")) return .DELETE;
    if (std.ascii.eqlIgnoreCase(m, "HEAD")) return .HEAD;
    if (std.ascii.eqlIgnoreCase(m, "OPTIONS")) return .OPTIONS;
    return null;
}

fn makeErrorResponse(allocator: std.mem.Allocator, msg: []const u8) ResponseData {
    return .{
        .error_message = allocator.dupe(u8, msg) catch null,
    };
}

pub fn send(allocator: std.mem.Allocator, opts: RequestOptions) ResponseData {
    const method = parseMethod(opts.method) orelse {
        return makeErrorResponse(allocator, "Metode HTTP tidak didukung");
    };

    const uri = std.Uri.parse(opts.url) catch {
        return makeErrorResponse(allocator, "Format URL tidak valid");
    };

    var threaded: std.Io.Threaded = .init(allocator, .{});
    defer threaded.deinit();

    var client: std.http.Client = .{
        .allocator = allocator,
        .io = threaded.io(),
    };
    defer client.deinit();

    var req = client.request(method, uri, .{
        .headers = .{
            .accept_encoding = .omit,
        },
        .extra_headers = opts.headers,
    }) catch |err| {
        return makeErrorResponse(allocator, @errorName(err));
    };
    defer req.deinit();

    if (opts.body) |payload| {
        req.transfer_encoding = .{ .content_length = payload.len };
        var send_buf: [4096]u8 = undefined;
        var bw = req.sendBody(&send_buf) catch |err| {
            return makeErrorResponse(allocator, @errorName(err));
        };
        bw.writer.writeAll(payload) catch |err| {
            return makeErrorResponse(allocator, @errorName(err));
        };
        bw.end() catch |err| {
            return makeErrorResponse(allocator, @errorName(err));
        };
    } else {
        req.sendBodiless() catch |err| {
            return makeErrorResponse(allocator, @errorName(err));
        };
    }

    var redirect_buf: [8 * 1024]u8 = undefined;
    var response = req.receiveHead(&redirect_buf) catch |err| {
        return makeErrorResponse(allocator, @errorName(err));
    };

    const status_code: u16 = @intFromEnum(response.head.status);
    const status_phrase: []const u8 = response.head.status.phrase() orelse "";

    var resp_headers: std.ArrayList(Header) = .empty;
    errdefer {
        for (resp_headers.items) |h| {
            allocator.free(h.name);
            allocator.free(h.value);
        }
        resp_headers.deinit(allocator);
    }

    var header_it = response.head.iterateHeaders();
    while (header_it.next()) |hdr| {
        const name_dup = allocator.dupe(u8, hdr.name) catch {
            return makeErrorResponse(allocator, "OutOfMemory");
        };
        errdefer allocator.free(name_dup);

        const val_dup = allocator.dupe(u8, hdr.value) catch {
            allocator.free(name_dup);
            return makeErrorResponse(allocator, "OutOfMemory");
        };

        resp_headers.append(allocator, .{
            .name = name_dup,
            .value = val_dup,
        }) catch {
            allocator.free(name_dup);
            allocator.free(val_dup);
            return makeErrorResponse(allocator, "OutOfMemory");
        };
    }

    var transfer_buf: [8 * 1024]u8 = undefined;
    const body_reader = response.reader(&transfer_buf);
    const body_bytes = body_reader.allocRemaining(allocator, .limited(opts.max_response_bytes)) catch |err| {
        for (resp_headers.items) |h| {
            allocator.free(h.name);
            allocator.free(h.value);
        }
        resp_headers.deinit(allocator);
        return makeErrorResponse(allocator, @errorName(err));
    };

    const owned_headers = resp_headers.toOwnedSlice(allocator) catch {
        allocator.free(body_bytes);
        for (resp_headers.items) |h| {
            allocator.free(h.name);
            allocator.free(h.value);
        }
        resp_headers.deinit(allocator);
        return makeErrorResponse(allocator, "OutOfMemory");
    };

    return .{
        .status = status_code,
        .status_text = status_phrase,
        .headers = owned_headers,
        .body = body_bytes,
        .error_message = null,
    };
}
