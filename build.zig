const std = @import("std");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});
    const opts = .{ .target = target, .optimize = optimize };
    const core = formatModule(b, target, optimize, true);
    const browser = b.resolveTargetQuery(.{ .cpu_arch = .wasm32, .os_tag = .wasi });
    const wasm_module = b.createModule(.{
        .root_source_file = b.path("src/wasm/quilldoc.zig"),
        .target = browser,
        .optimize = .ReleaseSafe,
        .link_libc = true,
    });
    wasm_module.addImport("quilldoc", formatModule(b, browser, .ReleaseSafe, false));
    wasm_module.export_symbol_names = &.{ "inputPtr", "inputCapacity", "outputPtr", "validate", "openHeader", "openDirectory", "findEntry", "decode", "project" };
    const wasm = b.addExecutable(.{ .name = "quilldoc", .root_module = wasm_module });
    wasm.entry = .disabled;
    wasm.wasi_exec_model = .reactor;
    wasm.stack_size = 2 << 20;
    wasm.max_memory = 80 << 20;
    const install_wasm = b.addInstallArtifact(wasm, .{});
    b.step("wasm", "Build the bounded scalar browser decoder").dependOn(&install_wasm.step);
    b.installArtifact(b.addLibrary(.{ .name = "quilldoc", .root_module = core }));
    const cli_module = b.createModule(.{ .root_source_file = b.path("src/cli/quilldoc.zig"), .target = target, .optimize = optimize });
    cli_module.addImport("quilldoc", core);
    const cli = b.addExecutable(.{ .name = "quilldoc", .root_module = cli_module });
    b.installArtifact(cli);
    const run_cli = b.addRunArtifact(cli);
    if (b.args) |args| run_cli.addArgs(args);
    b.step("quilldoc", "Inspect or validate a QuillDoc container").dependOn(&run_cli.step);
    const test_step = b.step("test", "Run unit, integration and conformance tests");
    const models = b.createModule(.{ .root_source_file = b.path("src/extraction/models.zig"), .target = target, .optimize = optimize });
    test_step.dependOn(&b.addRunArtifact(b.addTest(.{ .root_module = models })).step);
    const pack = b.createModule(.{ .root_source_file = b.path("src/ingest/pack.zig"), .target = target, .optimize = optimize });
    pack.addImport("quilldoc", core);
    test_step.dependOn(&b.addRunArtifact(b.addTest(.{ .root_module = pack })).step);
    const verify_pair = b.addRunArtifact(cli);
    verify_pair.addArg("validate");
    verify_pair.addFileArg(b.path("tests/conformance/compressed.quilldoc"));
    verify_pair.addArg("--previous");
    verify_pair.addFileArg(b.path("tests/conformance/previous.quilldoc"));
    verify_pair.expectStdOutEqual("valid revision pair\n");
    test_step.dependOn(&verify_pair.step);
    const reject = b.addRunArtifact(cli);
    reject.addArg("validate");
    reject.addFileArg(b.path("tests/conformance/cycle.quilldoc"));
    reject.expectExitCode(1);
    reject.expectStdErrEqual("quilldoc: InvalidFormat\n");
    test_step.dependOn(&reject.step);
    const inspect = b.addRunArtifact(cli);
    inspect.addArg("inspect");
    inspect.addFileArg(b.path("tests/conformance/minimal.quilldoc"));
    inspect.expectStdOutEqual(
        \\{"checked":"header, directory and manifest only","major":1,"minor":0,"document":"01900000000070008000000000000001","revision":"01900000000070008000000000000002","title":"Q","language":"und","bytes":1240,"chunks":12,"sources":0}
        \\
    );
    test_step.dependOn(&inspect.step);
    const fixtures = b.step("conformance", "Run QuillDoc fixtures");
    const unit = b.addTest(.{ .root_module = core });
    test_step.dependOn(&b.addRunArtifact(unit).step);
    const httpz = b.dependency("httpz", opts).module("httpz");
    const integration = b.createModule(.{ .root_source_file = b.path("tests/integration/httpz.zig"), .target = target, .optimize = optimize, .link_libc = true });
    integration.addImport("httpz", httpz);
    const backend = b.createModule(.{ .root_source_file = b.path("src/backend.zig"), .target = target, .optimize = optimize });
    backend.addImport("quilldoc", core);
    backend.addImport("pack", pack);
    backend.addImport("httpz", httpz);
    integration.addImport("backend", backend);
    integration.addImport("quilldoc", core);
    integration.addAnonymousImport("prior_book", .{ .root_source_file = b.path("tests/conformance/previous.quilldoc") });
    const api = b.createModule(.{ .root_source_file = b.path("src/server/main.zig"), .target = target, .optimize = optimize, .link_libc = true });
    api.addImport("backend", backend);
    api.addImport("httpz", httpz);
    const local = b.createModule(.{ .root_source_file = b.path("src/server/local.zig"), .target = target, .optimize = optimize, .link_libc = true });
    local.addImport("backend", backend);
    local.addImport("quilldoc", core);
    local.addAnonymousImport("example", .{ .root_source_file = b.path("tests/conformance/compressed.quilldoc") });
    const local_api = b.addExecutable(.{ .name = "quill-local", .root_module = local });
    b.step("local", "Build loopback-only Quill server").dependOn(&b.addInstallArtifact(local_api, .{}).step);
    const dev = b.addRunArtifact(local_api);
    b.step("dev", "Run Quill locally without cloud credentials").dependOn(&dev.step);
    const validator = b.createModule(.{ .root_source_file = b.path("src/worker/validate_main.zig"), .target = target, .optimize = optimize, .link_libc = true });
    validator.addImport("backend", backend);
    validator.addImport("httpz", httpz);
    const validation_worker = b.addExecutable(.{ .name = "quill-validate", .root_module = validator });
    b.step("validation-worker", "Build the private validation worker").dependOn(&b.addInstallArtifact(validation_worker, .{}).step);
    const dispatch = b.createModule(.{ .root_source_file = b.path("src/worker/dispatch.zig"), .target = target, .optimize = optimize, .link_libc = true });
    dispatch.addImport("backend", backend);
    const dispatcher = b.addExecutable(.{ .name = "quill-dispatch", .root_module = dispatch });
    b.step("dispatch", "Build the Cloud Tasks reconciliation worker").dependOn(&b.addInstallArtifact(dispatcher, .{}).step);
    const server = b.addExecutable(.{ .name = "quill-api", .root_module = api });
    b.step("api", "Build the Quill HTTP service").dependOn(&b.addInstallArtifact(server, .{}).step);
    test_step.dependOn(&b.addRunArtifact(b.addTest(.{ .root_module = integration })).step);
    const bench = b.createModule(.{ .root_source_file = b.path("tests/conformance/bench.zig"), .target = target, .optimize = optimize });
    bench.addImport("quilldoc", core);
    const run_bench = b.addRunArtifact(b.addExecutable(.{ .name = "bench", .root_module = bench }));
    if (b.args) |args| run_bench.addArgs(args);
    b.step("bench", "Measure structural validation or exercise range lookup").dependOn(&run_bench.step);
    const suite = b.createModule(.{ .root_source_file = b.path("tests/conformance/container.zig"), .target = target, .optimize = optimize });
    suite.addImport("quilldoc", core);
    const assignment = b.createModule(.{ .root_source_file = b.path("src/search/assignment.zig"), .target = target, .optimize = optimize });
    assignment.addImport("quilldoc", core);
    backend.addImport("assignment", assignment);
    integration.addAnonymousImport("book", .{ .root_source_file = b.path("tests/conformance/compressed.quilldoc") });
    integration.addAnonymousImport("exercise", .{ .root_source_file = b.path("tests/conformance/exercise.quilldoc") });
    const rank = b.createModule(.{ .root_source_file = b.path("src/search/rank.zig"), .target = target, .optimize = optimize });
    rank.addImport("quilldoc", core);
    test_step.dependOn(&b.addRunArtifact(b.addTest(.{ .root_module = rank })).step);
    suite.addImport("assignment", assignment);
    fixtures.dependOn(&b.addRunArtifact(b.addTest(.{ .root_module = suite })).step);
    test_step.dependOn(fixtures);
    const lexical = b.createModule(.{ .root_source_file = b.path("tests/integration/xapian.zig"), .target = target, .optimize = optimize, .link_libcpp = true });
    const postings = b.createModule(.{ .root_source_file = b.path("src/search/lexical.zig"), .target = target, .optimize = optimize });
    lexical.addImport("lexical", postings);
    lexical.addCSourceFile(.{ .file = b.path("native/lexical.cpp"), .flags = &.{"-std=c++17"} });
    lexical.addIncludePath(b.path(".tools/xapian-build/include"));
    lexical.addIncludePath(b.path(".tools/xapian-core-1.4.27/include"));
    lexical.addCSourceFile(.{ .file = b.path("tests/integration/xapian.cpp"), .flags = &.{"-std=c++17"} });
    lexical.addObjectFile(b.path(".tools/xapian-build/.libs/libxapian.a"));
    lexical.addObjectFile(b.path(".tools/epub/lib/libz.a"));
    b.step("xapian-test", "Local Xapian ABI test only").dependOn(&b.addRunArtifact(b.addTest(.{ .root_module = lexical })).step);

    const symbolic = b.createModule(.{ .root_source_file = b.path("tests/integration/symengine.zig"), .target = target, .optimize = optimize, .link_libcpp = true });
    const verifier = b.createModule(.{ .root_source_file = b.path("src/verification/check.zig"), .target = target, .optimize = optimize, .link_libcpp = true });
    for ([_]*std.Build.Module{ symbolic, verifier }) |module| {
        module.addIncludePath(b.path(".tools/symengine-0.14.0"));
        module.addIncludePath(b.path(".tools/symengine-build"));
        module.addIncludePath(b.path(".tools/math/include"));
        module.addObjectFile(b.path(".tools/symengine-build/symengine/libsymengine.a"));
        module.addObjectFile(b.path(".tools/math/lib/libgmp.a"));
    }
    b.step("verifier", "Build local isolated polynomial verifier").dependOn(&b.addInstallArtifact(b.addExecutable(.{ .name = "quill-verify", .root_module = verifier }), .{}).step);
    const symbolic_test = b.step("symengine-test", "Local SymEngine C API test");
    symbolic_test.dependOn(&b.addRunArtifact(b.addTest(.{ .root_module = symbolic })).step);
    symbolic_test.dependOn(&b.addRunArtifact(b.addTest(.{ .root_module = verifier })).step);
    const parser = b.createModule(.{ .root_source_file = b.path("src/ingest/pdf.zig"), .target = target, .optimize = optimize, .link_libc = true });
    parser.addIncludePath(b.path(".tools/pdfium/public"));
    const pdf = b.createModule(.{ .root_source_file = b.path("tests/integration/pdfium.zig"), .target = target, .optimize = optimize, .link_libc = true });
    pdf.addImport("pdf", parser);
    const probe = b.addObject(.{ .name = "pdfium-probe", .root_module = pdf });
    b.step("pdfium-headers", "Compile PDFium API probe without linking").dependOn(&probe.step);
    const pdf_test = b.createModule(.{ .root_source_file = b.path("tests/integration/pdfium.zig"), .target = target, .optimize = optimize, .link_libc = true });
    pdf_test.addImport("pdf", parser);
    const pdf_import = b.createModule(.{ .root_source_file = b.path("src/ingest/pdf_import.zig"), .target = target, .optimize = optimize });
    pdf_import.addImport("pdf", parser);
    pdf_import.addImport("quilldoc", core);
    pdf_import.addImport("pack", pack);
    pdf_test.addImport("pdf_import", pdf_import);
    pdf_test.addImport("pack", pack);
    pdf_test.addImport("quilldoc", core);
    pdf_test.addObjectFile(b.path(".tools/pdfium/out/Release/obj/libpdfium.a"));
    // GN's Linux target uses libstdc++. Zig's link_libcpp selects libc++.
    pdf_test.addObjectFile(b.path(".tools/pdfium/out/Release/libstdc++.so"));
    // Keep this C++ boundary on LLVM and LLD. The default Debug backend
    // faults in FPDF_LoadMemDocument64 with this archive.
    b.step("pdfium-test", "Render and extract text using the static PDFium library").dependOn(&b.addRunArtifact(b.addTest(.{ .root_module = pdf_test, .use_llvm = true, .use_lld = true })).step);
    const vector = b.createModule(.{ .root_source_file = b.path("tests/integration/usearch.zig"), .target = target, .optimize = optimize, .link_libcpp = true });
    const vectors = b.createModule(.{ .root_source_file = b.path("src/search/vector.zig"), .target = target, .optimize = optimize, .link_libc = true });
    vectors.addIncludePath(b.path(".tools/USearch-2.21.0/c"));
    vector.addImport("vector", vectors);
    const vector_bench = b.createModule(.{ .root_source_file = b.path("benchmarks/vector.zig"), .target = target, .optimize = optimize, .link_libcpp = true });
    vector_bench.addImport("vector", vectors);
    vector_bench.addObjectFile(b.path(".tools/usearch-build/libusearch_static_c.a"));
    b.step("bench-vector", "Compare synthetic USearch results against exact cosine").dependOn(&b.addRunArtifact(b.addExecutable(.{ .name = "bench-vector", .root_module = vector_bench })).step);
    vector.addIncludePath(b.path(".tools/USearch-2.21.0/c"));
    vector.addObjectFile(b.path(".tools/usearch-build/libusearch_static_c.a"));
    b.step("usearch-test", "Check static USearch C API").dependOn(&b.addRunArtifact(b.addTest(.{ .root_module = vector })).step);
    const epub = b.createModule(.{ .root_source_file = b.path("tests/integration/epub.zig"), .target = target, .optimize = optimize, .link_libc = true });
    const ocf = b.createModule(.{ .root_source_file = b.path("src/ingest/epub.zig"), .target = target, .optimize = optimize, .link_libc = true });
    ocf.addIncludePath(b.path(".tools/epub/include"));
    ocf.addIncludePath(b.path(".tools/epub/include/libxml2"));
    epub.addImport("epub", ocf);
    const epub_import = b.createModule(.{ .root_source_file = b.path("src/ingest/epub_import.zig"), .target = target, .optimize = optimize });
    epub_import.addImport("epub", ocf);
    epub_import.addImport("quilldoc", core);
    epub_import.addImport("pack", pack);
    epub.addImport("epub_import", epub_import);
    epub.addImport("pack", pack);
    epub.addImport("quilldoc", core);
    epub.addIncludePath(b.path(".tools/epub/include"));
    epub.addIncludePath(b.path(".tools/epub/include/libxml2"));
    for ([_][]const u8{ "zip", "xml2", "z" }) |lib| epub.addObjectFile(b.path(b.fmt(".tools/epub/lib/lib{s}.a", .{lib})));
    b.step("epub-test", "Check static EPUB libraries").dependOn(&b.addRunArtifact(b.addTest(.{ .root_module = epub })).step);
    const protoc = b.addSystemCommand(&.{ "protoc", "-I", b.pathFromRoot("proto") });
    const protobuf = b.dependency("protobuf", .{ .target = b.graph.host, .optimize = .Debug });
    // Upstream v4 registers its plugin artifact twice, making artifact lookup ambiguous.
    const generator = b.createModule(.{ .root_source_file = protobuf.path("bootstrapped-generator/main.zig"), .target = b.graph.host, .optimize = .Debug });
    generator.addImport("protobuf", protobuf.module("protobuf"));
    const plugin = b.addExecutable(.{ .name = "protoc-gen-zig", .root_module = generator });
    protoc.addPrefixedFileArg("--plugin=protoc-gen-zig=", plugin.getEmittedBin());
    const bindings = protoc.addPrefixedOutputDirectoryArg("--zig_out=", "bindings");
    const descriptor = protoc.addPrefixedOutputFileArg("--descriptor_set_out=", "quill.pb");
    protoc.addFileArg(b.path("proto/artifact.proto"));
    const contracts = b.createModule(.{ .root_source_file = bindings.path(b, "quill/v1.pb.zig"), .target = target, .optimize = optimize });
    contracts.addImport("protobuf", b.createModule(.{ .root_source_file = protobuf.path("src/protobuf.zig") }));
    const shard = b.createModule(.{ .root_source_file = b.path("src/search/shard.zig"), .target = target, .optimize = optimize });
    backend.addImport("quill_proto", contracts);
    shard.addImport("quill_proto", contracts);
    shard.addImport("rank", rank);
    shard.addImport("vector", vectors);
    shard.addImport("lexical", postings);
    shard.addImport("quilldoc", core);
    lexical.addImport("shard", shard);
    lexical.addImport("vector", vectors);
    lexical.addAnonymousImport("book", .{ .root_source_file = b.path("tests/conformance/compressed.quilldoc") });
    lexical.addImport("quilldoc", core);
    lexical.addObjectFile(b.path(".tools/usearch-build/libusearch_static_c.a"));
    const worker = b.createModule(.{ .root_source_file = b.path("src/worker/ingest.zig"), .target = target, .optimize = optimize, .link_libc = true });
    worker.addImport("quill_proto", contracts);
    worker.addImport("quilldoc", core);
    worker.addImport("pack", pack);
    worker.addImport("pdf", parser);
    worker.addImport("pdf_import", pdf_import);
    worker.addImport("epub_import", epub_import);
    worker.addObjectFile(b.path(".tools/pdfium/out/Release/obj/libpdfium.a"));
    worker.addObjectFile(b.path(".tools/pdfium/out/Release/libstdc++.so"));
    for ([_][]const u8{ "zip", "xml2", "z" }) |lib| worker.addObjectFile(b.path(b.fmt(".tools/epub/lib/lib{s}.a", .{lib})));
    const ingest = b.addExecutable(.{ .name = "quill-ingest", .root_module = worker, .use_llvm = true, .use_lld = true });
    b.step("ingest", "Build isolated draft ingestion worker").dependOn(&b.addInstallArtifact(ingest, .{}).step);
    const interop = b.createModule(.{ .root_source_file = b.path("tests/integration/protobuf.zig"), .target = target, .optimize = optimize });
    interop.addImport("quill_proto", contracts);
    test_step.dependOn(&b.addRunArtifact(b.addTest(.{ .root_module = interop })).step);
    const generate = b.step("proto", "Generate internal descriptors and Zig bindings");
    generate.dependOn(&b.addInstallFile(descriptor, "proto/quill.pb").step);
    generate.dependOn(&b.addInstallDirectory(.{ .source_dir = bindings, .install_dir = .prefix, .install_subdir = "proto" }).step);
}

fn formatModule(b: *std.Build, target: std.Build.ResolvedTarget, optimize: std.builtin.OptimizeMode, writer: bool) *std.Build.Module {
    const zstd = b.dependency("zstd", .{});
    const options = std.Build.Module.CreateOptions{
        .root_source_file = b.path("src/quilldoc/root.zig"),
        .target = target,
        .optimize = optimize,
        .link_libc = true,
    };
    const core = if (writer) b.addModule("quilldoc", options) else b.createModule(options);
    const unicode = b.dependency("utf8proc", .{});
    core.addIncludePath(unicode.path(""));
    core.addCSourceFile(.{ .file = unicode.path("utf8proc.c"), .flags = &.{"-DUTF8PROC_STATIC"} });
    core.addIncludePath(zstd.path("lib"));
    core.addCSourceFiles(.{ .root = zstd.path("lib"), .flags = &.{ "-DZSTD_DISABLE_ASM", "-DZSTD_LEGACY_SUPPORT=0" }, .files = &.{
        "common/debug.c",
        "common/entropy_common.c",
        "common/error_private.c",
        "common/fse_decompress.c",
        "common/pool.c",
        "common/threading.c",
        "common/xxhash.c",
        "common/zstd_common.c",
        "decompress/huf_decompress.c",
        "decompress/zstd_ddict.c",
        "decompress/zstd_decompress.c",
        "decompress/zstd_decompress_block.c",
    } });
    if (writer) core.addCSourceFiles(.{ .root = zstd.path("lib"), .flags = &.{ "-DZSTD_DISABLE_ASM", "-DZSTD_LEGACY_SUPPORT=0" }, .files = &.{
        "compress/fse_compress.c",
        "compress/hist.c",
        "compress/huf_compress.c",
        "compress/zstd_compress.c",
        "compress/zstd_compress_literals.c",
        "compress/zstd_compress_sequences.c",
        "compress/zstd_compress_superblock.c",
        "compress/zstd_double_fast.c",
        "compress/zstd_fast.c",
        "compress/zstd_lazy.c",
        "compress/zstd_ldm.c",
        "compress/zstd_opt.c",
        "compress/zstd_preSplit.c",
        "compress/zstdmt_compress.c",
    } });
    return core;
}
