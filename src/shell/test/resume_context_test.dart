import 'package:flutter_test/flutter_test.dart';
import 'package:shell/platform/model/event/process_info/process_info.serializable.dart';
import 'package:shell/window/model/resume_context.serializable.dart';
import 'package:shell/window/provider/resume_context_capture.dart';
import 'package:shell/window/widget/resume_context_summary.dart';

void main() {
  group('captureResumeContextFromProcessInfo', () {
    test('keeps the Steam app id of a Proton game', () {
      final info = ProcessInfoMessage(
        pid: 42,
        cmdline: const [r'Z:\home\user\games\Game.exe'],
        exe: '/opt/Proton/files/bin/wine64-preloader',
        steamAppId: '1091500',
        wine: WineInfoMessage(compatDataPath: '/steam/compatdata/1091500'),
      );

      final context = captureResumeContextFromProcessInfo(info)!;

      expect(context.steamAppId, '1091500');
      expect(context.displayCommand, 'steam://rungameid/1091500');
    });

    test('keeps the Steam app id of a native game', () {
      final info = ProcessInfoMessage(
        pid: 42,
        cmdline: const ['./Megabonk.x86_64'],
        exe: '/steam/steamapps/common/Megabonk/Megabonk.x86_64',
        steamAppId: '3405340',
      );

      final context = captureResumeContextFromProcessInfo(info)!;

      expect(context.steamAppId, '3405340');
      expect(context.wine, isNull);
      expect(context.displayCommand, 'steam://rungameid/3405340');
    });

    test('plain Wine is run again, not sent to Steam', () {
      final info = ProcessInfoMessage(
        pid: 42,
        cmdline: const [r'C:\App.exe'],
        exe: '/usr/bin/wine-preloader',
        wine: WineInfoMessage(prefix: '/home/user/.wine'),
      );

      final context = captureResumeContextFromProcessInfo(info)!;
      expect(context.steamAppId, isNull);
      expect(context.wine, isNotNull);
    });

    test('keeps the Wine configuration of a plain Wine program', () {
      final info = ProcessInfoMessage(
        pid: 42,
        cmdline: const [r'C:\App.exe'],
        exe: '/usr/bin/wine64-preloader',
        wine: WineInfoMessage(
          prefix: '/home/user/.wine',
          environment: const {
            'WINEPREFIX': '/home/user/.wine',
            'WINEFSYNC': '1',
          },
        ),
      );

      final context = captureResumeContextFromProcessInfo(info)!;
      expect(context.wine!.environment, {
        'WINEPREFIX': '/home/user/.wine',
        'WINEFSYNC': '1',
      });
    });

    test('Proton outside Steam is neither a Steam game nor rerun', () {
      final info = ProcessInfoMessage(
        pid: 42,
        cmdline: const [r'Z:\Game.exe'],
        exe: '/umu/GE-Proton/files/bin/wine64-preloader',
        wine: WineInfoMessage(compatDataPath: '/prefixes/game'),
      );

      final context = captureResumeContextFromProcessInfo(info)!;
      expect(context.steamAppId, isNull);
      expect(context.wine, isNull);
    });

    test('a Proton game is left to Steam, not run through Wine', () {
      final info = ProcessInfoMessage(
        pid: 42,
        cmdline: const [r'Z:\Game.exe'],
        exe: '/opt/Proton/files/bin/wine',
        steamAppId: '570',
        wine: WineInfoMessage(
          compatDataPath: '/steam/compatdata/570',
          environment: const {'WINEPREFIX': '/steam/compatdata/570/pfx'},
        ),
      );

      expect(captureResumeContextFromProcessInfo(info)!.wine, isNull);
    });

    test('captures command line, cwd and executable', () {
      final info = ProcessInfoMessage(
        pid: 42,
        cgroup: '/user.slice/app.scope',
        cmdline: const ['/usr/bin/code', '/home/user/project'],
        cwd: '/home/user/project',
        exe: '/usr/bin/code',
      );

      final context = captureResumeContextFromProcessInfo(info)!;

      expect(context.workingDirectory, '/home/user/project');
      expect(context.argv, ['/usr/bin/code', '/home/user/project']);
      expect(context.executable, '/usr/bin/code');
      expect(context.terminal, isNull);
      expect(context.capturedAt, isNotNull);
    });

    test("prefers a terminal shell's cwd over the emulator process cwd", () {
      final info = ProcessInfoMessage(
        pid: 10,
        cmdline: const ['foot'],
        cwd: '/home/user',
        exe: '/usr/bin/foot',
        terminal: TerminalInfoMessage(
          shell: ProcessDescriptorMessage(
            pid: 11,
            cmdline: const ['bash'],
            cwd: '/home/user/src',
            exe: '/usr/bin/bash',
          ),
        ),
      );

      final context = captureResumeContextFromProcessInfo(info)!;

      expect(context.workingDirectory, '/home/user/src');
      expect(context.terminal?.shell, '/usr/bin/bash');
      expect(context.terminal?.workingDirectory, '/home/user/src');
    });

    test('captures an allowlisted foreground program', () {
      final info = ProcessInfoMessage(
        pid: 10,
        cmdline: const ['foot'],
        cwd: '/home/user',
        exe: '/usr/bin/foot',
        terminal: TerminalInfoMessage(
          shell: ProcessDescriptorMessage(
            pid: 11,
            cmdline: const ['bash'],
            cwd: '/home/user/src',
            exe: '/usr/bin/bash',
          ),
          foreground: ProcessDescriptorMessage(
            pid: 12,
            cmdline: const ['htop', '-d', '10'],
            cwd: '/home/user/src',
            exe: '/usr/bin/htop',
          ),
        ),
      );

      final context = captureResumeContextFromProcessInfo(
        info,
        isExecutable: (path) => path == '/usr/bin/htop',
      )!;

      expect(context.terminal?.foreground?.program, '/usr/bin/htop');
      expect(context.terminal?.foreground?.arguments, ['-d', '10']);
    });

    test('drops a foreground program that is not allowlisted', () {
      final info = ProcessInfoMessage(
        pid: 10,
        cmdline: const ['foot'],
        cwd: '/home/user',
        exe: '/usr/bin/foot',
        terminal: TerminalInfoMessage(
          shell: ProcessDescriptorMessage(
            pid: 11,
            cmdline: const ['bash'],
            cwd: '/home/user/src',
            exe: '/usr/bin/bash',
          ),
          foreground: ProcessDescriptorMessage(
            pid: 12,
            cmdline: const ['ssh', 'host'],
            exe: '/usr/bin/ssh',
          ),
        ),
      );

      final context = captureResumeContextFromProcessInfo(
        info,
        isExecutable: (_) => true,
      )!;

      expect(context.terminal, isNotNull);
      expect(context.terminal?.foreground, isNull);
      expect(context.workingDirectory, '/home/user/src');
    });

    test('drops an allowlisted program that is missing', () {
      final info = ProcessInfoMessage(
        pid: 10,
        terminal: TerminalInfoMessage(
          shell: ProcessDescriptorMessage(
            pid: 11,
            cmdline: const ['bash'],
            cwd: '/home/user/src',
            exe: '/usr/bin/bash',
          ),
          foreground: ProcessDescriptorMessage(
            pid: 12,
            cmdline: const ['htop'],
            exe: '/usr/bin/htop',
          ),
        ),
      );

      final context = captureResumeContextFromProcessInfo(
        info,
        isExecutable: (_) => false,
      )!;

      expect(context.terminal?.foreground, isNull);
    });

    test('returns null when /proc gave nothing useful', () {
      expect(captureResumeContextFromProcessInfo(null), isNull);
      expect(
        captureResumeContextFromProcessInfo(ProcessInfoMessage(pid: 1)),
        isNull,
      );
    });

    test('round-trips a terminal foreground through JSON', () {
      const context = ResumeContext(
        workingDirectory: '/home/user/src',
        argv: ['foot'],
        executable: '/usr/bin/foot',
        terminal: TerminalResumeContext(
          shell: '/usr/bin/bash',
          workingDirectory: '/home/user/src',
          foreground: ForegroundProgram(
            program: '/usr/bin/htop',
            arguments: ['-d', '10'],
          ),
        ),
      );

      final decoded = ResumeContext.fromJson(context.toJson());

      expect(decoded.terminal?.foreground?.program, '/usr/bin/htop');
      expect(decoded.terminal?.foreground?.arguments, ['-d', '10']);
    });

    test('compares contexts ignoring the capture timestamp', () {
      final first = ResumeContext(
        workingDirectory: '/home/user',
        argv: const ['app'],
        capturedAt: DateTime(2026),
      );
      final second = first.copyWith(capturedAt: DateTime(2027));
      final different = first.copyWith(workingDirectory: '/tmp');

      expect(sameResumeContext(first, second), isTrue);
      expect(sameResumeContext(first, different), isFalse);
      expect(sameResumeContext(null, null), isTrue);
      expect(sameResumeContext(first, null), isFalse);
    });
  });

  group('resumeContextSummary', () {
    test('describes a terminal directory and foreground program', () {
      final summary = resumeContextSummary(
        const ResumeContext(
          workingDirectory: '/home/user/src',
          terminal: TerminalResumeContext(
            workingDirectory: '/home/user/src',
            foreground: ForegroundProgram(program: '/usr/bin/nvim'),
          ),
        ),
        homeDirectory: '/home/user',
      );

      expect(summary, '~/src — nvim');
    });

    test('describes a document', () {
      final summary = resumeContextSummary(
        const ResumeContext(
          workingDirectory: '/home/user',
          argv: ['app', '/home/user/report.pdf'],
        ),
        homeDirectory: '/home/user',
      );

      expect(summary, 'report.pdf');
    });

    test('only names what the launch will open', () {
      const context = ResumeContext(
        argv: ['firefox', 'https://discord.com', '/home/user/a.pdf'],
      );
      String? summary(ResumeContext context, String exec) =>
          resumeContextSummary(context, title: 'Tab', execTemplate: exec);

      expect(summary(context, 'firefox %u'), 'a.pdf');
      expect(summary(context, 'firefox'), 'Tab');
      expect(
        summary(context.copyWith(ownsCommand: false), 'firefox %u'),
        'Tab',
      );
    });

    test("never names the program's own installation files", () {
      final summary = resumeContextSummary(
        const ResumeContext(
          workingDirectory: '/home/user',
          argv: [
            '/usr/lib/zotero/zotero-bin',
            '-app',
            '/usr/lib/zotero/application.ini',
          ],
          executable: '/usr/lib/zotero/zotero-bin',
        ),
        title: 'My Library - Zotero',
        homeDirectory: '/home/user',
      );

      expect(summary, 'My Library - Zotero');
    });

    test('falls back to the title instead of the application cwd', () {
      expect(
        resumeContextSummary(
          const ResumeContext(workingDirectory: '/home/user/src'),
          title: 'Code - OSS',
          homeDirectory: '/home/user',
        ),
        'Code - OSS',
      );
      expect(
        resumeContextSummary(
          const ResumeContext(workingDirectory: '/home/user'),
          homeDirectory: '/home/user',
        ),
        isNull,
      );
      expect(resumeContextSummary(null, title: 'Mozilla'), 'Mozilla');
    });

    test('keeps a terminal directory even when the title is available', () {
      final summary = resumeContextSummary(
        const ResumeContext(
          workingDirectory: '/home/user',
          terminal: TerminalResumeContext(workingDirectory: '/home/user'),
        ),
        title: 'user@host:~',
        homeDirectory: '/home/user',
      );

      expect(summary, '~');
    });
  });
}
