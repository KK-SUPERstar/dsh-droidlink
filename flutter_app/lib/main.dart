import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'core/app_state.dart';
import 'core/native_bridge.dart';
import 'ui/home_page.dart';
import 'ui/pair_page.dart';
import 'relay_tls.dart';

const String kAppVersion = '0.3.19';
const int kAppBuild = 23;

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  installRelayTrust();
  runApp(const DshApp());
}

class DshApp extends StatefulWidget {
  const DshApp({super.key});

  @override
  State<DshApp> createState() => _DshAppState();
}

class _DshAppState extends State<DshApp> with WidgetsBindingObserver {
  final AppState state = AppState();
  // 缓存 ThemeData 实例：避免每次状态通知都生成新 ThemeData 触发全局主题插值动画。
  late final ThemeData _lightTheme = buildTheme(Brightness.light);
  late final ThemeData _darkTheme = buildTheme(Brightness.dark);

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    state.boot();
  }

  bool _wasBackgrounded = false;

  @override
  void didChangeAppLifecycleState(AppLifecycleState life) {
    state.setAppForeground(life == AppLifecycleState.resumed);
    if (life == AppLifecycleState.paused || life == AppLifecycleState.hidden) {
      if (!_wasBackgrounded) {
        _wasBackgrounded = true;
        state.markAppBackgrounded();
        // 退后台时收起输入法焦点，回来时不自动弹键盘把页面顶跳。
        FocusManager.instance.primaryFocus?.unfocus();
      }
    } else if (life == AppLifecycleState.resumed) {
      if (_wasBackgrounded) {
        _wasBackgrounded = false;
        state.onAppResumed();
      }
    } else if (life == AppLifecycleState.detached) {
      _wasBackgrounded = false;
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    state.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return _DshRoot(
      state: state,
      lightTheme: _lightTheme,
      darkTheme: _darkTheme,
    );
  }
}

/// 只在「启动完成 / 是否已配对 / 主题」真正变化时重建 MaterialApp；
/// 流式输出、计时、滚动这类每秒几十次的状态通知不再把整棵应用树连同 Navigator 重建。
class _DshRoot extends StatefulWidget {
  final AppState state;
  final ThemeData lightTheme;
  final ThemeData darkTheme;

  const _DshRoot({
    required this.state,
    required this.lightTheme,
    required this.darkTheme,
  });

  @override
  State<_DshRoot> createState() => _DshRootState();
}

class _DshRootState extends State<_DshRoot> {
  late String _gate;

  String get _sig =>
      '${widget.state.booted}|${widget.state.paired}|${widget.state.themeMode}';

  @override
  void initState() {
    super.initState();
    _gate = _sig;
    widget.state.addListener(_onState);
  }

  @override
  void didUpdateWidget(covariant _DshRoot oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.state != widget.state) {
      oldWidget.state.removeListener(_onState);
      widget.state.addListener(_onState);
      _gate = _sig;
    }
  }

  @override
  void dispose() {
    widget.state.removeListener(_onState);
    super.dispose();
  }

  void _onState() {
    final next = _sig;
    if (next != _gate && mounted) {
      setState(() => _gate = next);
    }
  }

  @override
  Widget build(BuildContext context) {
    final state = widget.state;
    return AppScope(
      state: state,
      child: MaterialApp(
        title: 'DSH',
        debugShowCheckedModeBanner: false,
        theme: widget.lightTheme,
        darkTheme: widget.darkTheme,
        themeMode: state.themeMode,
        themeAnimationDuration: Duration.zero,
        home: _WindowChrome(
          child: !state.booted
              ? const Scaffold(body: Center(child: CircularProgressIndicator()))
              : (state.paired ? const HomePage() : const PairPage()),
        ),
      ),
    );
  }
}

/// 跟随 Flutter 当前主题同步安卓窗口底色和系统栏图标颜色：
/// 防止切后台/恢复/输入法收起时在 Flutter 首帧前露出系统白底或纯黑。
class _WindowChrome extends StatelessWidget {
  final Widget child;
  const _WindowChrome({required this.child});

  static int? _lastBg;

  @override
  Widget build(BuildContext context) {
    final dark = Theme.of(context).brightness == Brightness.dark;
    final bg = dark ? const Color(0xFF15171C) : Colors.white;
    if (_lastBg != bg.value) {
      _lastBg = bg.value;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        NativeBridge.setWindowBackground(bg.value);
      });
    }
    final overlay = SystemUiOverlayStyle(
      statusBarColor: Colors.transparent,
      statusBarIconBrightness: dark ? Brightness.light : Brightness.dark,
      statusBarBrightness: dark ? Brightness.dark : Brightness.light,
      systemNavigationBarColor: bg,
      systemNavigationBarDividerColor: bg,
      systemNavigationBarIconBrightness: dark ? Brightness.light : Brightness.dark,
    );
    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: overlay,
      child: child,
    );
  }
}

/// 一套配色照着 chat-demo / deepseek 那套来：白底、蓝紫强调色、用户气泡浅蓝灰、AI 回复不带气泡。
ThemeData buildTheme(Brightness brightness) {
  const seed = Color(0xFF4D6BFE);
  final dark = brightness == Brightness.dark;
  final scheme = ColorScheme.fromSeed(seedColor: seed, brightness: brightness);
  return ThemeData(
    useMaterial3: true,
    brightness: brightness,
    colorScheme: scheme,
    scaffoldBackgroundColor: dark ? const Color(0xFF15171C) : Colors.white,
    appBarTheme: AppBarTheme(
      backgroundColor: dark ? const Color(0xFF15171C) : Colors.white,
      surfaceTintColor: Colors.transparent,
      elevation: 0,
      centerTitle: true,
      titleTextStyle: TextStyle(
        fontSize: 16,
        fontWeight: FontWeight.w600,
        color: dark ? Colors.white : const Color(0xFF1A1A1A),
      ),
      iconTheme: IconThemeData(
        color: dark ? Colors.white70 : const Color(0xFF4B4B4B),
      ),
    ),
    dividerTheme: DividerThemeData(
      color: dark ? const Color(0xFF2A2D34) : const Color(0xFFEFEFEF),
      thickness: 1,
    ),
    inputDecorationTheme: InputDecorationTheme(
      filled: true,
      fillColor: dark ? const Color(0xFF21242B) : const Color(0xFFF5F5F7),
      hintStyle: TextStyle(
        color: dark ? Colors.white38 : const Color(0xFF9A9A9A),
      ),
      border: OutlineInputBorder(
        borderRadius: BorderRadius.circular(22),
        borderSide: BorderSide.none,
      ),
    ),
    snackBarTheme: const SnackBarThemeData(behavior: SnackBarBehavior.floating),
    // 所有底部弹层统一成纯白 / 深灰底，不走 Material 3 的紫色调表面色。
    bottomSheetTheme: BottomSheetThemeData(
      backgroundColor: dark ? const Color(0xFF181B21) : Colors.white,
      modalBackgroundColor: dark ? const Color(0xFF181B21) : Colors.white,
      surfaceTintColor: Colors.transparent,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
    ),
  );
}

/// 把 AppState 递到每个页面，省掉全局单例。
class AppScope extends InheritedNotifier<AppState> {
  const AppScope({super.key, required AppState state, required super.child})
    : super(notifier: state);

  static AppState of(BuildContext context) {
    final scope = context.dependOnInheritedWidgetOfExactType<AppScope>();
    assert(scope != null, 'AppScope 没套在上面');
    return scope!.notifier!;
  }

  /// 只取实例、不订阅整份 AppState 通知（给按独立 ValueNotifier 刷新的小组件用，
  /// 避免流式输出每帧都重建底栏/外框）。
  static AppState read(BuildContext context) {
    final scope = context.getInheritedWidgetOfExactType<AppScope>();
    assert(scope != null, 'AppScope 没套在上面');
    return scope!.notifier!;
  }
}

/// 会话列表的**独立**通知源（审计 P1）：抽屉/搜索只订阅它，
/// 流式 token、live 文本、待办这类每帧几十次的状态通知不再重建整个抽屉。
/// AppState 在 navWorkspaces / _wsSessions / sessionsLoading 等**会话列表相关**
/// 状态变化时才调它的 notifyListeners。
class SessionListScope extends InheritedNotifier<ChangeNotifier> {
  const SessionListScope({
    super.key,
    required ChangeNotifier notifier,
    required super.child,
  }) : super(notifier: notifier);

  static ChangeNotifier of(BuildContext context) {
    final scope = context
        .dependOnInheritedWidgetOfExactType<SessionListScope>();
    assert(scope != null, 'SessionListScope 没套在上面');
    return scope!.notifier!;
  }
}
