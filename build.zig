const std = @import("std");

pub fn build(builder: *std.Build) void {
    const target = builder.standardTargetOptions(.{});
    const optimize = builder.standardOptimizeOption(.{});
    const package = @import("build.zig.zon");
    const core = builder.addModule("paintz", .{
        .root_source_file = builder.path("src/root.zig"),
        .target = target,
        .optimize = optimize,
    });
    const build_options = builder.addOptions();
    build_options.addOption([]const u8, "version", package.version);
    const frontend_module = builder.createModule(.{
        .root_source_file = builder.path("src/frontend.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{.{ .name = "paintz", .module = core }},
    });
    const plugin_abi = builder.addModule("paintz_plugin_abi", .{
        .root_source_file = builder.path("src/plugin_abi.zig"),
        .target = target,
        .optimize = optimize,
    });
    const plugin_host = builder.createModule(.{
        .root_source_file = builder.path("src/plugin_host.zig"),
        .target = target,
        .optimize = optimize,
        .link_libc = target.result.os.tag == .linux,
        .imports = &.{ .{ .name = "paintz", .module = core }, .{ .name = "frontend", .module = frontend_module }, .{ .name = "plugin_abi", .module = plugin_abi } },
    });
    if (target.result.os.tag == .windows) plugin_host.linkSystemLibrary("kernel32", .{});
    const executable = builder.addExecutable(.{
        .name = "paint-z",
        .root_module = builder.createModule(.{
            .root_source_file = builder.path("src/main.zig"),
            .target = target,
            .optimize = optimize,
            .imports = &.{ .{ .name = "paintz", .module = core }, .{ .name = "frontend", .module = frontend_module }, .{ .name = "build_options", .module = build_options.createModule() }, .{ .name = "plugin_host", .module = plugin_host } },
        }),
    });
    builder.installArtifact(executable);
    const run = builder.addRunArtifact(executable);
    run.addPassthruArgs();
    builder.step("run", "Run the paint-z command line editor").dependOn(&run.step);
    const tests = builder.addRunArtifact(builder.addTest(.{ .root_module = core }));
    const cli_tests = builder.addRunArtifact(builder.addTest(.{ .root_module = executable.root_module }));
    const test_step = builder.step("test", "Run core and command tests with leak detection");
    test_step.dependOn(&tests.step);
    test_step.dependOn(&cli_tests.step);
    const frontend_tests = builder.addRunArtifact(builder.addTest(.{ .root_module = frontend_module }));
    test_step.dependOn(&frontend_tests.step);
    const plugin_tests = builder.addRunArtifact(builder.addTest(.{ .root_module = plugin_host }));
    test_step.dependOn(&plugin_tests.step);
    const plugin_abi_tests = builder.addRunArtifact(builder.addTest(.{ .root_module = plugin_abi }));
    test_step.dependOn(&plugin_abi_tests.step);
    const library = builder.addLibrary(.{
        .name = "paintz",
        .linkage = .dynamic,
        .root_module = builder.createModule(.{
            .root_source_file = builder.path("src/c_api.zig"),
            .target = target,
            .optimize = optimize,
            .imports = &.{ .{ .name = "paintz", .module = core }, .{ .name = "frontend", .module = frontend_module }, .{ .name = "build_options", .module = build_options.createModule() } },
        }),
    });
    const install_library = builder.addInstallArtifact(library, .{});
    builder.getInstallStep().dependOn(&install_library.step);
    builder.installFile("include/paint-z.h", "include/paint-z.h");
    const sample_plugin = builder.addLibrary(.{
        .name = "paintz-invert",
        .linkage = .dynamic,
        .root_module = builder.createModule(.{
            .root_source_file = builder.path("examples/invert_plugin.zig"),
            .target = target,
            .optimize = optimize,
            .imports = &.{.{ .name = "plugin_abi", .module = plugin_abi }},
        }),
    });
    const install_plugin = builder.addInstallArtifact(sample_plugin, .{});
    builder.step("plugin-example", "Build and install the Zig invert effect plugin").dependOn(&install_plugin.step);
    const plugin_smoke = builder.addRunArtifact(builder.addExecutable(.{
        .name = "plugin-smoke",
        .root_module = builder.createModule(.{
            .root_source_file = builder.path("tests/plugin_smoke.zig"),
            .target = target,
            .optimize = optimize,
            .imports = &.{ .{ .name = "paintz", .module = core }, .{ .name = "plugin_host", .module = plugin_host } },
        }),
    }));
    plugin_smoke.addArtifactArg(sample_plugin);
    plugin_smoke.addArtifactArg(library);
    builder.step("plugin-smoke", "Load a Zig effect plugin and verify transaction behavior").dependOn(&plugin_smoke.step);
    const extension_plugin = builder.addLibrary(.{
        .name = "paintz-extensions",
        .linkage = .dynamic,
        .root_module = builder.createModule(.{
            .root_source_file = builder.path("examples/extensions_plugin.zig"),
            .target = target,
            .optimize = optimize,
            .imports = &.{.{ .name = "plugin_abi", .module = plugin_abi }},
        }),
    });
    const install_extension = builder.addInstallArtifact(extension_plugin, .{});
    builder.step("extension-example", "Build and install the Zig workspace extensions").dependOn(&install_extension.step);
    const extension_smoke = builder.addRunArtifact(builder.addExecutable(.{
        .name = "extension-smoke",
        .root_module = builder.createModule(.{
            .root_source_file = builder.path("tests/extension_smoke.zig"),
            .target = target,
            .optimize = optimize,
            .imports = &.{.{ .name = "plugin_host", .module = plugin_host }},
        }),
    }));
    extension_smoke.addArtifactArg(extension_plugin);
    const extension_smoke_step = builder.step("extension-smoke", "Load and exercise all Zig extension interfaces");
    extension_smoke_step.dependOn(&extension_smoke.step);
    const abi_test = builder.addExecutable(.{ .name = "c-abi-test", .root_module = builder.createModule(.{ .target = target, .optimize = optimize, .link_libc = true }) });
    abi_test.root_module.addCSourceFile(.{ .file = builder.path("tests/c_api.c"), .flags = &.{ "-std=c11", "-Wall", "-Wextra", "-Werror" } });
    abi_test.root_module.addIncludePath(builder.path("include"));
    abi_test.root_module.linkLibrary(library);
    const abi_run = builder.addRunArtifact(abi_test);
    test_step.dependOn(&abi_run.step);
    const api_translate = builder.addTranslateC(.{
        .root_source_file = builder.path("include/paint-z.h"),
        .target = target,
        .optimize = optimize,
    });
    const gui_module = builder.createModule(.{
        .root_source_file = builder.path("src/native/main.zig"),
        .target = target,
        .optimize = optimize,
        .link_libc = true,
        .imports = &.{.{ .name = "paint_z_api", .module = api_translate.createModule() }},
    });
    gui_module.addImport("paintz", core);
    gui_module.addImport("plugin_host", plugin_host);
    gui_module.addImport("plugin_abi", plugin_abi);
    const generator_module = builder.createModule(.{
        .root_source_file = builder.path("src/native/localization_generator.zig"),
        .target = builder.graph.host,
        .optimize = .safe,
    });
    const generator = builder.addRunArtifact(builder.addExecutable(.{
        .name = "paint-z-localization",
        .root_module = generator_module,
    }));
    generator.addFileArg(builder.path("src/native/messages.csv"));
    const english = generator.addOutputFileArg("messages.zig");
    const translations = generator.addOutputDirectoryArg("translations");
    gui_module.addImport("messages", builder.createModule(.{ .root_source_file = english }));
    const install_translations = builder.addInstallDirectory(.{
        .source_dir = translations,
        .install_dir = .bin,
        .install_subdir = "translations",
    });
    builder.getInstallStep().dependOn(&install_translations.step);
    builder.step("translations", "Generate and install the native language packs").dependOn(&install_translations.step);
    const generator_tests = builder.addRunArtifact(builder.addTest(.{ .root_module = generator_module }));
    test_step.dependOn(&generator_tests.step);
    if (target.result.os.tag == .windows) {
        const win32_translate = builder.addTranslateC(.{
            .root_source_file = builder.path("src/native/win32.h"),
            .target = target,
            .optimize = optimize,
        });
        win32_translate.defineCMacro("WIN32_LEAN_AND_MEAN", "1");
        gui_module.addImport("win32", win32_translate.createModule());
    }
    const gui = builder.addExecutable(.{
        .name = "paint-z-gui",
        .root_module = gui_module,
    });
    gui.root_module.addIncludePath(builder.path("include"));
    gui.root_module.linkLibrary(library);
    switch (target.result.os.tag) {
        .windows => {
            gui.subsystem = .windows;
            gui.root_module.linkSystemLibrary("user32", .{});
            gui.root_module.linkSystemLibrary("gdi32", .{});
            gui.root_module.linkSystemLibrary("dwmapi", .{});
            gui.root_module.linkSystemLibrary("advapi32", .{});
            gui.root_module.linkSystemLibrary("oleacc", .{});
            gui.root_module.linkSystemLibrary("ole32", .{});
            gui.root_module.linkSystemLibrary("uuid", .{});
            gui.root_module.linkSystemLibrary("oleaut32", .{});
            gui.root_module.addWin32ResourceFile(.{ .file = builder.path("src/native/windows.rc") });
        },
        .linux => gui.root_module.addRPathSpecial("$ORIGIN/../lib"),
        else => @panic("The native UI supports Windows and Linux only"),
    }
    const install_gui = builder.addInstallArtifact(gui, .{});
    install_gui.step.dependOn(&install_library.step);
    builder.getInstallStep().dependOn(&install_gui.step);
    const gui_tests = builder.addRunArtifact(builder.addTest(.{ .root_module = gui_module }));
    test_step.dependOn(&gui_tests.step);
    const installed_gui: std.Build.LazyPath = .{ .relative = .{ .base = .install_bin, .sub_path = gui.out_filename } };
    const gui_run = std.Build.Step.Run.create(builder, "run installed paint-z-gui");
    gui_run.addFileArg(installed_gui);
    gui_run.step.dependOn(&install_gui.step);
    gui_run.step.dependOn(&install_translations.step);
    gui_run.addPassthruArgs();
    builder.step("gui", "Run the native painting workspace").dependOn(&gui_run.step);
    const smoke = std.Build.Step.Run.create(builder, "smoke test installed paint-z-gui");
    smoke.addFileArg(installed_gui);
    smoke.addArg("--smoke-test");
    smoke.step.dependOn(&install_gui.step);
    smoke.step.dependOn(&install_translations.step);
    builder.step("smoke", "Exercise the native UI and shared library without a display").dependOn(&smoke.step);
    const extension_gui_smoke = std.Build.Step.Run.create(builder, "exercise workspace extensions without a display");
    extension_gui_smoke.addFileArg(installed_gui);
    extension_gui_smoke.addArg("--extension-smoke-test");
    extension_gui_smoke.addArtifactArg(extension_plugin);
    _ = extension_gui_smoke.addOutputFileArg("plugin-motion.y4m");
    _ = extension_gui_smoke.addOutputFileArg("plugin-image.pzimg");
    extension_gui_smoke.step.dependOn(&install_gui.step);
    extension_gui_smoke.step.dependOn(&install_translations.step);
    extension_smoke_step.dependOn(&extension_gui_smoke.step);
    const market_smoke = std.Build.Step.Run.create(builder, "exercise native market with a local reference plugin");
    market_smoke.addFileArg(installed_gui);
    market_smoke.addArg("--market-smoke-test");
    market_smoke.addArtifactArg(extension_plugin);
    _ = market_smoke.addOutputDirectoryArg("market-store");
    market_smoke.step.dependOn(&install_gui.step);
    builder.step("market-smoke", "Exercise marketplace installation, consent, rollback and removal offline").dependOn(&market_smoke.step);
}
