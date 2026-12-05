import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' show ImageFilter;

import 'package:ffmpeg_kit_flutter_new/ffmpeg_kit.dart';
import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart' show Ticker;
import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;
import 'package:liquid_glass_widgets/liquid_glass_widgets.dart';
import 'package:path_provider/path_provider.dart';
import 'package:video_player/video_player.dart';

// ===========================================================================
// Konstanta & helper
// ===========================================================================

const _muted = Color(0xFF9A9CA5);
const _cardColor = Color(0xE60E0F12);

/// true = api putih/abu (hitam-putih). false = api oranye.
const bool kMonoFlame = true;

const MethodChannel _native = MethodChannel('toolpack/save');

Color _w(double o) => Color.fromRGBO(255, 255, 255, _cl(o, 0, 1));

double _cl(double v, double a, double b) => v < a ? a : (v > b ? b : v);

IconData _kindIcon(String kind) => kind == 'video'
    ? Icons.movie_rounded
    : (kind == 'audio' ? Icons.music_note_rounded : Icons.image_rounded);

String _fmt(Duration d) {
  final m = d.inMinutes.remainder(60).toString().padLeft(2, '0');
  final s = d.inSeconds.remainder(60).toString().padLeft(2, '0');
  return '$m:$s';
}

/// Pegas satu dimensi yang terus berjalan (tanpa restart), jadi gerakannya mulus.
class _Sp {
  _Sp(double v)
      : x = v,
        t = v;
  double x;
  double t;
  double v = 0;
  double k = 380;
  double z = .62;

  bool get settled => (x - t).abs() < .0008 && v.abs() < .02;

  void to(double target, {double k = 380, double z = .62}) {
    t = target;
    this.k = k;
    this.z = z;
  }

  void snap(double value) {
    x = value;
    t = value;
    v = 0;
  }

  void step(double dt) {
    final c = 2 * z * math.sqrt(k);
    var rem = dt;
    while (rem > 1e-9) {
      final h = rem > .008 ? .008 : rem;
      rem -= h;
      v += (-k * (x - t) - c * v) * h;
      x += v * h;
    }
  }
}

/// Menjalankan sekumpulan pegas lewat satu Ticker; berhenti sendiri saat diam.
class _Runner {
  _Runner(TickerProvider vsync, this.springs) {
    _ticker = vsync.createTicker(_onTick);
  }
  final List<_Sp> springs;
  final ValueNotifier<int> tick = ValueNotifier<int>(0);
  late final Ticker _ticker;
  Duration _last = Duration.zero;

  void kick() {
    if (!_ticker.isActive) {
      _last = Duration.zero;
      _ticker.start();
    }
  }

  void _onTick(Duration elapsed) {
    var dt = (elapsed - _last).inMicroseconds / 1000000.0;
    _last = elapsed;
    if (dt <= 0) dt = 1 / 60;
    if (dt > .034) dt = .034;
    var allSettled = true;
    for (final s in springs) {
      s.step(dt);
      if (!s.settled) allSettled = false;
    }
    if (allSettled) {
      for (final s in springs) {
        s.x = s.t;
        s.v = 0;
      }
      _ticker.stop();
    }
    tick.value++;
  }

  void dispose() {
    _ticker.dispose();
    tick.dispose();
  }
}

// ===========================================================================
// Model & penyimpanan pustaka
// ===========================================================================

class LibItem {
  LibItem({
    required this.name,
    required this.path,
    required this.uri,
    required this.kind,
    required this.folder,
    DateTime? time,
  }) : time = time ?? DateTime.now();

  final String name;
  final String path;
  final String uri;
  final String kind; // video | audio | image
  final String folder;
  final DateTime time;

  String get mime => kind == 'video'
      ? 'video/mp4'
      : (kind == 'audio' ? 'audio/mpeg' : 'image/jpeg');

  Map<String, dynamic> toJson() => {
        'name': name,
        'path': path,
        'uri': uri,
        'kind': kind,
        'folder': folder,
        'time': time.millisecondsSinceEpoch,
      };

  factory LibItem.fromJson(Map<String, dynamic> j) => LibItem(
        name: (j['name'] ?? '').toString(),
        path: (j['path'] ?? '').toString(),
        uri: (j['uri'] ?? '').toString(),
        kind: (j['kind'] ?? 'video').toString(),
        folder: (j['folder'] ?? '').toString(),
        time: DateTime.fromMillisecondsSinceEpoch((j['time'] ?? 0) as int),
      );
}

class _Store {
  static Future<File> _file() async {
    final d = await getApplicationDocumentsDirectory();
    return File('${d.path}/toolpack_library.json');
  }

  static Future<List<LibItem>> load() async {
    try {
      final f = await _file();
      if (!await f.exists()) return [];
      final list = jsonDecode(await f.readAsString()) as List<dynamic>;
      return [
        for (final e in list) LibItem.fromJson(e as Map<String, dynamic>),
      ];
    } catch (_) {
      return [];
    }
  }

  static Future<void> save(List<LibItem> items) async {
    try {
      final f = await _file();
      await f.writeAsString(jsonEncode([for (final i in items) i.toJson()]));
    } catch (_) {}
  }
}

// ===========================================================================
// main
// ===========================================================================

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await LiquidGlassWidgets.initialize();
  runApp(
    LiquidGlassWidgets.wrap(
      child: const ToolboxApp(),
      brightnessResolver: Theme.maybeBrightnessOf,
    ),
  );
}

class ToolboxApp extends StatelessWidget {
  const ToolboxApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Toolbox',
      debugShowCheckedModeBanner: false,
      themeMode: ThemeMode.dark,
      darkTheme: ThemeData(
        brightness: Brightness.dark,
        useMaterial3: true,
        colorScheme: const ColorScheme.dark(
          primary: Colors.white,
          onPrimary: Colors.black,
          secondary: Colors.white,
          surface: Color(0xFF0E0F12),
        ),
        textSelectionTheme:
            const TextSelectionThemeData(cursorColor: Colors.white),
        progressIndicatorTheme: ProgressIndicatorThemeData(
          color: Colors.white,
          linearTrackColor: _w(.12),
        ),
      ),
      // Paket glass tidak menyediakan Material ancestor.
      builder: (context, child) =>
          Material(type: MaterialType.transparency, child: child!),
      home: const Shell(),
    );
  }
}

// ===========================================================================
// Latar belakang: wallpaper hitam-putih + gradasi langit di atas sesuai jam
// ===========================================================================

Color _skyColor(DateTime t) {
  final h = t.hour + t.minute / 60.0;
  const keys = <double>[0, 5, 8.5, 13, 16.5, 18.5, 20.5, 24];
  const cols = <Color>[
    Color(0xFF7B3FE4), // malam: ungu
    Color(0xFF6A5CFF), // subuh/pagi: ungu kebiruan
    Color(0xFF3F7DFF), // pagi menuju siang: biru
    Color(0xFF2E9BFF), // siang: biru
    Color(0xFFFF8A3D), // sore: oranye
    Color(0xFFFF6A4D), // senja
    Color(0xFF7B3FE4), // malam: ungu
    Color(0xFF7B3FE4),
  ];
  for (var i = 0; i < keys.length - 1; i++) {
    if (h <= keys[i + 1]) {
      final f = (h - keys[i]) / (keys[i + 1] - keys[i]);
      return Color.lerp(cols[i], cols[i + 1], f)!;
    }
  }
  return cols.last;
}

class TpBackdrop extends StatelessWidget {
  const TpBackdrop({super.key, required this.now});
  final DateTime now;

  @override
  Widget build(BuildContext context) {
    final c = _skyColor(now);
    return Stack(
      fit: StackFit.expand,
      children: [
        Image.asset('assets/wallpaper.jpg', fit: BoxFit.cover, cacheWidth: 720),
        FractionallySizedBox(
          alignment: Alignment.topCenter,
          heightFactor: .30,
          child: DecoratedBox(
            decoration: BoxDecoration(
              gradient: LinearGradient(
                begin: Alignment.topCenter,
                end: Alignment.bottomCenter,
                colors: [c.withAlpha(170), c.withAlpha(0)],
              ),
            ),
          ),
        ),
      ],
    );
  }
}

// ===========================================================================
// Shell: GlassScaffold + GlassTabBar.minimizable
// ===========================================================================

class Shell extends StatefulWidget {
  const Shell({super.key});

  @override
  State<Shell> createState() => _ShellState();
}

class _ShellState extends State<Shell> {
  int _tab = 0;
  final List<LibItem> _items = [];
  LibItem? _toast;
  int _toastSeq = 0;
  Timer? _clock;
  Widget _bg = TpBackdrop(now: DateTime.now());
  final _homeKey = GlobalKey<_HomePageState>();
  late Widget _home;
  late Widget _search;
  late Widget _lib;
  final Widget _me = const MePage();

  // Bar mengecil jadi lingkaran saat scroll turun, membesar saat scroll naik / tap.
  final _minimize = GlassTabBarMinimizeController(
    behavior: GlassBarMinimizeBehavior.onScrollDown,
  );

  @override
  void initState() {
    super.initState();
    _buildPages();
    _clock = Timer.periodic(const Duration(minutes: 10), (_) {
      if (mounted) setState(() => _bg = TpBackdrop(now: DateTime.now()));
    });
    _Store.load().then((l) {
      if (!mounted || l.isEmpty) return;
      setState(() {
        _items.addAll(l);
        _buildPages();
      });
    });
  }

  @override
  void dispose() {
    _clock?.cancel();
    _minimize.dispose();
    super.dispose();
  }

  // Halaman dibangun sekali dan dipakai ulang, supaya pindah tab ringan.
  void _buildPages() {
    _home = HomePage(
      key: _homeKey,
      items: _items,
      onSaved: _saved,
      onOpen: _open,
    );
    _search = SearchPage(onOpenTikTok: _openTikTok);
    _lib = LibraryPage(items: _items, onOpen: _open);
  }

  void _saved(LibItem it) {
    _items.insert(0, it);
    _Store.save(_items);
    setState(() {
      _toast = it;
      _toastSeq++;
      _buildPages();
    });
  }

  void _open(LibItem it) => openItemSheet(context, it);

  void _openTikTok() {
    setState(() => _tab = 0);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _homeKey.currentState?.openTikTok();
    });
  }

  @override
  Widget build(BuildContext context) {
    final pages = <Widget>[_home, _search, _lib, _me];
    final top = MediaQuery.of(context).padding.top;

    return GlassScaffold(
      background: _bg,
      statusBarStyle: GlassStatusBarStyle.light,
      body: NotificationListener<ScrollNotification>(
        onNotification: (n) {
          _minimize.handleNotification(n);
          return false;
        },
        child: Stack(
          children: [
            for (var i = 0; i < pages.length; i++)
              Positioned.fill(
                child: _PageHost(active: i == _tab, child: pages[i]),
              ),
            Positioned(
              top: top + 10,
              left: 14,
              right: 14,
              child: _toast == null
                  ? const SizedBox.shrink()
                  : TpToast(
                      key: ValueKey(_toastSeq),
                      item: _toast!,
                      onTap: () {
                        final it = _toast!;
                        setState(() => _toast = null);
                        _open(it);
                      },
                      onDone: () {
                        if (mounted) setState(() => _toast = null);
                      },
                    ),
            ),
          ],
        ),
      ),
      bottomBar: GlassTabBar.minimizable(
        tabs: const [
          GlassTab(icon: Icon(Icons.home_rounded), label: 'Beranda'),
          GlassTab(icon: Icon(Icons.search_rounded), label: 'Cari'),
          GlassTab(icon: Icon(Icons.library_music_rounded), label: 'Pustaka'),
          GlassTab(icon: Icon(Icons.person_rounded), label: 'Kamu'),
        ],
        selectedIndex: _tab,
        onTabSelected: (i) {
          setState(() => _tab = i);
          _minimize.expand();
        },
        minimizeController: _minimize,
        onMinimizedTabTap: _minimize.expand,
      ),
    );
  }
}

/// Satu halaman tab: fade + geser halus, lalu disembunyikan (tidak digambar)
/// setelah selesai. TickerMode ada DI DALAM animasi, jadi fade tidak macet.
class _PageHost extends StatefulWidget {
  const _PageHost({required this.active, required this.child});
  final bool active;
  final Widget child;

  @override
  State<_PageHost> createState() => _PageHostState();
}

class _PageHostState extends State<_PageHost> {
  late bool _visible = widget.active;

  @override
  void didUpdateWidget(_PageHost old) {
    super.didUpdateWidget(old);
    if (widget.active && !_visible) _visible = true;
  }

  @override
  Widget build(BuildContext context) {
    return Offstage(
      offstage: !_visible,
      child: IgnorePointer(
        ignoring: !widget.active,
        child: AnimatedOpacity(
          opacity: widget.active ? 1 : 0,
          duration: const Duration(milliseconds: 240),
          curve: Curves.easeOutCubic,
          onEnd: () {
            if (!widget.active && _visible && mounted) {
              setState(() => _visible = false);
            }
          },
          child: AnimatedSlide(
            offset: widget.active ? Offset.zero : const Offset(0, .02),
            duration: const Duration(milliseconds: 300),
            curve: Curves.easeOutCubic,
            child: TickerMode(
              enabled: widget.active,
              child: RepaintBoundary(child: widget.child),
            ),
          ),
        ),
      ),
    );
  }
}

// ===========================================================================
// Widget dasar
// ===========================================================================

EdgeInsets _pagePadding(BuildContext context) => EdgeInsets.fromLTRB(
      18,
      MediaQuery.of(context).padding.top + 28,
      18,
      170,
    );

InputDecoration _fieldDeco(String hint, {IconData? icon}) => InputDecoration(
      hintText: hint,
      hintStyle: const TextStyle(color: _muted),
      prefixIcon: icon == null ? null : Icon(icon, color: _muted),
      filled: true,
      fillColor: _w(.07),
      contentPadding: const EdgeInsets.symmetric(horizontal: 20, vertical: 18),
      border: OutlineInputBorder(
        borderRadius: BorderRadius.circular(28),
        borderSide: BorderSide.none,
      ),
      focusedBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(28),
        borderSide: BorderSide(color: _w(.35)),
      ),
    );

String _greeting() {
  final h = DateTime.now().hour;
  if (h < 11) return 'Selamat pagi';
  if (h < 15) return 'Selamat siang';
  if (h < 18) return 'Selamat sore';
  return 'Selamat malam';
}

class _Card extends StatelessWidget {
  const _Card({required this.child, this.padding = const EdgeInsets.all(18)});
  final Widget child;
  final EdgeInsets padding;

  @override
  Widget build(BuildContext context) {
    return Container(
      margin: const EdgeInsets.only(bottom: 12),
      padding: padding,
      decoration: BoxDecoration(
        color: _cardColor,
        borderRadius: BorderRadius.circular(28),
        border: Border.all(color: _w(.06)),
      ),
      child: child,
    );
  }
}

class _Title extends StatelessWidget {
  const _Title(this.text);
  final String text;

  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.only(bottom: 18),
        child: Text(
          text,
          style: const TextStyle(
            fontSize: 34,
            fontWeight: FontWeight.w800,
            letterSpacing: -0.5,
          ),
        ),
      );
}

class _Caption extends StatelessWidget {
  const _Caption(this.text);
  final String text;

  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.fromLTRB(6, 16, 0, 8),
        child: Text(
          text.toUpperCase(),
          style: const TextStyle(
            color: _muted,
            fontSize: 12.5,
            fontWeight: FontWeight.w700,
            letterSpacing: 1.1,
          ),
        ),
      );
}

/// Border liquid glass: putih dan hitam selang-seling di sepanjang tepi.
class _EdgePainter extends CustomPainter {
  _EdgePainter(this.radius, this.strength);
  final double radius;
  final double strength;

  @override
  void paint(Canvas canvas, Size size) {
    final s = _cl(strength, 0, 1);
    final rect = Offset.zero & size;
    final rr = RRect.fromRectAndRadius(
      rect.deflate(.75),
      Radius.circular(radius),
    );
    final white = Color.fromRGBO(255, 255, 255, .70 + .25 * s);
    final black = Color.fromRGBO(0, 0, 0, .55 + .20 * s);
    final paint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.5
      ..shader = LinearGradient(
        begin: Alignment.topLeft,
        end: Alignment.bottomRight,
        colors: [white, black, white, black, white],
        stops: const [0, .25, .5, .75, 1],
      ).createShader(rect);
    canvas.drawRRect(rr, paint);
  }

  @override
  bool shouldRepaint(_EdgePainter old) =>
      old.radius != radius || old.strength != strength;
}

/// Permukaan kaca: blur + gradasi putih + border hitam-putih selang-seling.
class TpGlass extends StatelessWidget {
  const TpGlass({
    super.key,
    required this.child,
    this.radius = 28,
    this.blur = 18,
    this.strength = 0,
    this.glow = 0,
    this.padding = EdgeInsets.zero,
  });
  final Widget child;
  final double radius;
  final double blur;
  final double strength;
  final double glow;
  final EdgeInsetsGeometry padding;

  @override
  Widget build(BuildContext context) {
    final st = _cl(strength, 0, 1);
    final gl = _cl(glow, 0, 1);
    return DecoratedBox(
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(radius),
        boxShadow: [BoxShadow(color: _w(.15 * gl), blurRadius: 26)],
      ),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(radius),
        child: BackdropFilter(
          filter: ImageFilter.blur(sigmaX: blur, sigmaY: blur),
          child: CustomPaint(
            foregroundPainter: _EdgePainter(radius, st),
            child: Container(
              padding: padding,
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(radius),
                gradient: LinearGradient(
                  begin: Alignment.topCenter,
                  end: Alignment.bottomCenter,
                  colors: [_w(.20 + .12 * st), _w(.07 + .07 * st)],
                ),
              ),
              child: child,
            ),
          ),
        ),
      ),
    );
  }
}

/// Efek tekan ala iOS: mengecil saat ditekan, membal saat dilepas.
class TpPressable extends StatefulWidget {
  const TpPressable({
    super.key,
    required this.child,
    this.onTap,
    this.scale = .96,
  });
  final Widget child;
  final VoidCallback? onTap;
  final double scale;

  @override
  State<TpPressable> createState() => _TpPressableState();
}

class _TpPressableState extends State<TpPressable> {
  bool _down = false;

  void _set(bool v) {
    if (_down != v) setState(() => _down = v);
  }

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTapDown: (_) => _set(true),
      onTapUp: (_) => _set(false),
      onTapCancel: () => _set(false),
      onTap: widget.onTap,
      child: AnimatedScale(
        scale: _down ? widget.scale : 1,
        duration: Duration(milliseconds: _down ? 120 : 520),
        curve: _down ? Curves.easeOut : Curves.elasticOut,
        child: widget.child,
      ),
    );
  }
}

/// Muncul bertahap: fade + naik pelan.
class TpAppear extends StatelessWidget {
  const TpAppear({super.key, required this.child, this.delay = 0});
  final Widget child;
  final int delay;

  @override
  Widget build(BuildContext context) {
    final total = 700 + delay;
    return TweenAnimationBuilder<double>(
      tween: Tween<double>(begin: 0, end: 1),
      duration: Duration(milliseconds: total),
      curve: Interval(delay / total, 1, curve: Curves.easeOutCubic),
      builder: (context, v, ch) => Opacity(
        opacity: _cl(v, 0, 1),
        child: Transform.translate(offset: Offset(0, 30 * (1 - v)), child: ch),
      ),
      child: child,
    );
  }
}

/// Buka/tutup bagian UI dengan animasi tinggi + fade.
class TpReveal extends StatelessWidget {
  const TpReveal({super.key, required this.show, required this.child});
  final bool show;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    return AnimatedSize(
      duration: const Duration(milliseconds: 420),
      curve: Curves.easeOutCubic,
      alignment: Alignment.topCenter,
      child: AnimatedSwitcher(
        duration: const Duration(milliseconds: 300),
        switchInCurve: Curves.easeOutCubic,
        transitionBuilder: (c, a) => FadeTransition(opacity: a, child: c),
        child: show
            ? KeyedSubtree(key: const ValueKey('show'), child: child)
            : const SizedBox(key: ValueKey('hide'), width: double.infinity),
      ),
    );
  }
}

// ===========================================================================
// Tombol liquid glass: bisa ditahan, mengikuti jari, membal saat dilepas
// ===========================================================================

class TpButton extends StatefulWidget {
  const TpButton({
    super.key,
    required this.label,
    required this.onTap,
    this.icon,
    this.busy = false,
  });
  final String label;
  final VoidCallback? onTap;
  final IconData? icon;
  final bool busy;

  @override
  State<TpButton> createState() => _TpButtonState();
}

class _TpButtonState extends State<TpButton> with TickerProviderStateMixin {
  final _p = _Sp(0);
  final _x = _Sp(0);
  final _y = _Sp(0);
  late final _Runner _run = _Runner(this, [_p, _x, _y]);
  bool _held = false;

  bool get _enabled => widget.onTap != null && !widget.busy;

  @override
  void dispose() {
    _run.dispose();
    super.dispose();
  }

  void _onDown(PointerDownEvent e) {
    if (!_enabled) return;
    _held = true;
    _p.to(1, k: 340, z: .6);
    _run.kick();
    HapticFeedback.selectionClick();
  }

  void _onMove(PointerMoveEvent e) {
    if (!_held) return;
    final box = context.findRenderObject() as RenderBox?;
    if (box == null) return;
    final d = e.localPosition - Offset(box.size.width / 2, box.size.height / 2);
    _x.to(_cl(d.dx * .09, -10, 10), k: 420, z: .9);
    _y.to(_cl(d.dy * .16, -5, 5), k: 420, z: .9);
    _run.kick();
  }

  void _release() {
    if (!_held) return;
    _held = false;
    _p.to(0, k: 240, z: .48);
    _x.to(0, k: 240, z: .5);
    _y.to(0, k: 240, z: .5);
    _run.kick();
  }

  @override
  Widget build(BuildContext context) {
    final content = Center(
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (widget.busy)
            const SizedBox(
              width: 18,
              height: 18,
              child: CircularProgressIndicator(
                strokeWidth: 2,
                color: Colors.white,
              ),
            )
          else if (widget.icon != null)
            Icon(widget.icon, size: 20),
          if (widget.busy || widget.icon != null) const SizedBox(width: 10),
          Text(
            widget.label,
            style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w700),
          ),
        ],
      ),
    );

    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: _enabled ? widget.onTap : null,
      // Menyerap geseran vertikal: menahan/menggeser jari di tombol
      // tidak ikut menggulir halaman.
      onVerticalDragUpdate: (_) {},
      child: Listener(
        onPointerDown: _onDown,
        onPointerMove: _onMove,
        onPointerUp: (_) => _release(),
        onPointerCancel: (_) => _release(),
        child: ValueListenableBuilder<int>(
          valueListenable: _run.tick,
          builder: (context, _, __) {
            final p = _cl(_p.x, 0, 1.2);
            return Opacity(
              opacity: (_enabled || widget.busy) ? 1 : .45,
              child: Transform.translate(
                offset: Offset(_x.x, _y.x),
                child: Transform.scale(
                  scale: 1 + .06 * _p.x,
                  child: SizedBox(
                    height: 56,
                    child: TpGlass(
                      radius: 28,
                      strength: p,
                      glow: p,
                      child: content,
                    ),
                  ),
                ),
              ),
            );
          },
        ),
      ),
    );
  }
}

// ===========================================================================
// Pemilih opsi: pil gelap seperti navbar yang meluncur, bisa digeser
// ===========================================================================

class TpChoice extends StatefulWidget {
  const TpChoice({
    super.key,
    required this.labels,
    required this.index,
    required this.onChanged,
  });
  final List<String> labels;
  final int index; // -1 = belum memilih
  final ValueChanged<int> onChanged;

  @override
  State<TpChoice> createState() => _TpChoiceState();
}

class _TpChoiceState extends State<TpChoice> with TickerProviderStateMixin {
  static const double _h = 58;
  static const double _outer = 20;
  static const double _ring = 26;
  static const double _gapIn = 9;
  static const double _minGap = 12;
  static const double _padPill = 9;
  static const double _pillH = 44;

  final _px = _Sp(0);
  final _pw = _Sp(80);
  final _g = _Sp(0);
  final _vis = _Sp(0);
  late final _Runner _run = _Runner(this, [_px, _pw, _g, _vis]);

  double _width = 0;
  double _fs = 15.5;
  List<double> _left = const [];
  List<double> _wid = const [];

  bool _active = false;
  bool _moved = false;
  double _downX = 0;
  double _downY = 0;
  double _lastX = 0;

  double _textW(String s, double fs) {
    final tp = TextPainter(
      text: TextSpan(
        text: s,
        style: TextStyle(fontSize: fs, fontWeight: FontWeight.w700),
      ),
      textDirection: TextDirection.ltr,
      maxLines: 1,
    )..layout();
    return tp.width;
  }

  void _compute(double width) {
    final n = widget.labels.length;
    var fs = 15.5;
    double content(double f) {
      var sum = 0.0;
      for (final l in widget.labels) {
        sum += _ring + _gapIn + _textW(l, f);
      }
      return sum;
    }

    final avail = width - 2 * _outer;
    var total = content(fs);
    if (total + (n - 1) * _minGap > avail) {
      final fixed = n * (_ring + _gapIn);
      final textSum = total - fixed;
      final room = avail - (n - 1) * _minGap - fixed;
      fs = _cl(fs * room / textSum, 10, 15.5);
      total = content(fs);
    }
    final gap = n > 1 ? _cl((avail - total) / (n - 1), 0, 999) : 0.0;
    final left = <double>[];
    final wid = <double>[];
    var x = _outer;
    for (final l in widget.labels) {
      final w = _ring + _gapIn + _textW(l, fs);
      left.add(x);
      wid.add(w);
      x += w + gap;
    }
    _fs = fs;
    _left = left;
    _wid = wid;
  }

  double _tx(int k) => _left[k] - _padPill;
  double _tw(int k) => _wid[k] + 2 * _padPill;
  double _cx(int k) => _left[k] + _wid[k] / 2;

  int _nearest(double x) {
    var best = 0;
    var bd = double.infinity;
    for (var k = 0; k < _left.length; k++) {
      final d = (x - _cx(k)).abs();
      if (d < bd) {
        bd = d;
        best = k;
      }
    }
    return best;
  }

  void _goTo(int k, {bool animate = true}) {
    if (_left.isEmpty) return;
    if (!animate) {
      _px.snap(_tx(k));
      _pw.snap(_tw(k));
    } else {
      _px.to(_tx(k), k: 360, z: .6);
      _pw.to(_tw(k), k: 360, z: .62);
    }
  }

  @override
  void dispose() {
    _run.dispose();
    super.dispose();
  }

  @override
  void didUpdateWidget(TpChoice old) {
    super.didUpdateWidget(old);
    if (_active || old.index == widget.index || _left.isEmpty) return;
    if (widget.index >= 0) {
      _vis.to(1, k: 300, z: .8);
      _goTo(widget.index);
    } else {
      _vis.to(0, k: 300, z: .9);
    }
    _run.kick();
  }

  void _down(PointerDownEvent e) {
    if (_left.isEmpty) return;
    _active = true;
    _moved = false;
    _downX = e.localPosition.dx;
    _lastX = _downX;
    _downY = e.position.dy;
    final k = _nearest(_downX);
    if (_vis.x < .05) _goTo(k, animate: false);
    _goTo(k);
    _vis.to(1, k: 300, z: .8);
    _g.to(1, k: 320, z: .58);
    _run.kick();
    HapticFeedback.selectionClick();
  }

  void _move(PointerMoveEvent e) {
    if (!_active) return;
    final x = e.localPosition.dx;
    _lastX = x;
    if ((x - _downX).abs() > 6) _moved = true;
    final k = _nearest(x);
    final w = _tw(k);
    final cx = _cl(x, _cx(0), _cx(_left.length - 1));
    _px.to(cx - w / 2, k: 520, z: .9);
    _pw.to(w, k: 380, z: .85);
    _run.kick();
  }

  void _up(PointerUpEvent e) {
    if (!_active) return;
    _active = false;
    final scrolled = (e.position.dy - _downY).abs() > 14 && !_moved;
    if (scrolled) {
      _revert();
      return;
    }
    final k = _nearest(_lastX);
    _goTo(k);
    _g.to(0, k: 260, z: .5);
    _run.kick();
    if (k != widget.index) {
      HapticFeedback.lightImpact();
      widget.onChanged(k);
    }
  }

  void _revert() {
    if (_left.isEmpty) return;
    _active = false;
    _g.to(0, k: 260, z: .5);
    if (widget.index >= 0) {
      _goTo(widget.index);
    } else {
      _vis.to(0, k: 300, z: .9);
    }
    _run.kick();
  }

  Widget _pill(double h) {
    final vis = _cl(_vis.x, 0, 1);
    if (vis < .01) return const SizedBox.shrink();
    final grab = _cl(_g.x, 0, 1);
    final w = _pw.x < 0 ? 0.0 : _pw.x;
    final fill = Color.lerp(
      const Color(0x66000000),
      const Color(0x33FFFFFF),
      grab,
    )!;
    return Align(
      alignment: Alignment.topLeft,
      child: Transform.translate(
        offset: Offset(_px.x, (h - _pillH) / 2),
        child: Opacity(
          opacity: vis,
          child: Transform.scale(
            scale: 1 + .07 * _g.x,
            child: SizedBox(
              width: w,
              height: _pillH,
              child: DecoratedBox(
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(_pillH / 2),
                  boxShadow: [BoxShadow(color: _w(.16 * grab), blurRadius: 22)],
                ),
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(_pillH / 2),
                  child: BackdropFilter(
                    filter: ImageFilter.blur(
                      sigmaX: .001 + 10 * grab,
                      sigmaY: .001 + 10 * grab,
                    ),
                    child: CustomPaint(
                      foregroundPainter: _EdgePainter(_pillH / 2, grab),
                      child: Container(
                        decoration: BoxDecoration(
                          color: fill,
                          borderRadius: BorderRadius.circular(_pillH / 2),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _option(int k) {
    final sel = k == widget.index;
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        AnimatedContainer(
          duration: const Duration(milliseconds: 250),
          width: _ring,
          height: _ring,
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            color: _w(sel ? .14 : .08),
            border: Border.all(color: _w(sel ? .65 : .32), width: 1.5),
          ),
          alignment: Alignment.center,
          child: AnimatedScale(
            scale: sel ? 1 : 0,
            duration: const Duration(milliseconds: 380),
            curve: Curves.easeOutBack,
            child: Container(
              width: 11,
              height: 11,
              decoration: const BoxDecoration(
                color: Colors.white,
                shape: BoxShape.circle,
              ),
            ),
          ),
        ),
        const SizedBox(width: _gapIn),
        AnimatedDefaultTextStyle(
          duration: const Duration(milliseconds: 250),
          style: TextStyle(
            fontSize: _fs,
            fontWeight: FontWeight.w700,
            color: sel ? Colors.white : _muted,
          ),
          child: Text(widget.labels[k], maxLines: 1, softWrap: false),
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    return Listener(
      onPointerDown: _down,
      onPointerMove: _move,
      onPointerUp: _up,
      onPointerCancel: (_) => _revert(),
      child: Container(
        height: _h,
        decoration: BoxDecoration(
          color: _w(.05),
          borderRadius: BorderRadius.circular(_h / 2),
          border: Border.all(color: _w(.12)),
        ),
        child: LayoutBuilder(
          builder: (context, cons) {
            if (_width != cons.maxWidth ||
                _left.length != widget.labels.length) {
              _width = cons.maxWidth;
              _compute(_width);
              WidgetsBinding.instance.addPostFrameCallback((_) {
                if (!mounted || _active || _left.isEmpty) return;
                if (widget.index >= 0) {
                  _goTo(widget.index, animate: false);
                  _vis.snap(1);
                }
                _run.tick.value++;
              });
            }
            return Stack(
              clipBehavior: Clip.none,
              children: [
                Positioned.fill(
                  child: IgnorePointer(
                    child: ValueListenableBuilder<int>(
                      valueListenable: _run.tick,
                      builder: (context, _, __) => _pill(cons.maxHeight),
                    ),
                  ),
                ),
                for (var k = 0; k < _left.length; k++)
                  Positioned(
                    left: _left[k],
                    top: 0,
                    bottom: 0,
                    child: _option(k),
                  ),
              ],
            );
          },
        ),
      ),
    );
  }
}

// ===========================================================================
// Api beranda (digambar sendiri, ringan)
// ===========================================================================

class TpFlame extends StatefulWidget {
  const TpFlame({super.key, this.size = 48});
  final double size;

  @override
  State<TpFlame> createState() => _TpFlameState();
}

class _TpFlameState extends State<TpFlame>
    with SingleTickerProviderStateMixin {
  late final AnimationController _c = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 1800),
  )..repeat();

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: widget.size,
      height: widget.size * 1.15,
      child: RepaintBoundary(
        child: CustomPaint(painter: _FlamePainter(_c)),
      ),
    );
  }
}

class _FlamePainter extends CustomPainter {
  _FlamePainter(this.c) : super(repaint: c);
  final Animation<double> c;

  static const double _tau = math.pi * 2;

  void _layer(Canvas canvas, Size s, double t, double scale, double phase,
      List<Color> cols) {
    final w = s.width;
    final h = s.height;
    final sway = math.sin(t * _tau + phase) * w * .045;
    final flick = 1 + .06 * math.sin(t * _tau * 3 + phase * 1.7);
    final cx = w / 2;
    final baseY = h * .98;
    final fh = h * .92 * scale * flick;
    final hw = w * .30 * scale;
    final tipX = cx + sway * 2.2;
    final tipY = baseY - fh;

    final path = Path()
      ..moveTo(cx, baseY)
      ..cubicTo(cx - hw * 1.7, baseY - fh * .02, cx - hw * .9 + sway,
          baseY - fh * .62, tipX, tipY)
      ..cubicTo(cx + hw * .9 + sway, baseY - fh * .62, cx + hw * 1.7,
          baseY - fh * .02, cx, baseY)
      ..close();

    final paint = Paint()
      ..shader = LinearGradient(
        begin: Alignment.bottomCenter,
        end: Alignment.topCenter,
        colors: cols,
      ).createShader(Rect.fromLTWH(0, tipY, w, fh));
    canvas.drawPath(path, paint);
  }

  @override
  void paint(Canvas canvas, Size size) {
    final t = c.value;
    final w = size.width;
    final h = size.height;

    canvas.drawCircle(
      Offset(w / 2, h * .70),
      w * .40,
      Paint()
        ..color = kMonoFlame
            ? const Color.fromRGBO(255, 255, 255, .16)
            : const Color.fromRGBO(255, 120, 20, .22)
        ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 12),
    );

    if (kMonoFlame) {
      _layer(canvas, size, t, 1.0, 0.0, const [
        Color.fromRGBO(255, 255, 255, .20),
        Color.fromRGBO(255, 255, 255, .55),
      ]);
      _layer(canvas, size, t, .68, 1.3, const [
        Color.fromRGBO(255, 255, 255, .45),
        Color.fromRGBO(255, 255, 255, .85),
      ]);
      _layer(canvas, size, t, .38, 2.6, const [
        Color.fromRGBO(255, 255, 255, .85),
        Color.fromRGBO(255, 255, 255, 1),
      ]);
    } else {
      _layer(canvas, size, t, 1.0, 0.0,
          const [Color(0xFFFF3D00), Color(0xFFFF8A00)]);
      _layer(canvas, size, t, .68, 1.3,
          const [Color(0xFFFF8F00), Color(0xFFFFC107)]);
      _layer(canvas, size, t, .38, 2.6,
          const [Color(0xFFFFD54F), Color(0xFFFFF8E1)]);
    }

    final ember = Paint();
    for (var i = 0; i < 5; i++) {
      final pt = (t + i * .2) % 1;
      final x = w / 2 + math.sin(t * _tau + i * 1.9) * w * .22 * pt;
      final y = h * .72 - pt * h * .78;
      final a = (1 - pt) * .8;
      ember.color = kMonoFlame
          ? Color.fromRGBO(255, 255, 255, a)
          : Color.fromRGBO(255, 190, 70, a);
      canvas.drawCircle(Offset(x, y), (1 - pt) * w * .03 + .6, ember);
    }
  }

  @override
  bool shouldRepaint(_FlamePainter old) => false;
}

// ===========================================================================
// Notifikasi unduhan: kaca, hilang 3 detik, garis RGB penanda waktu, bisa diklik
// ===========================================================================

class TpToast extends StatefulWidget {
  const TpToast({
    super.key,
    required this.item,
    required this.onTap,
    required this.onDone,
  });
  final LibItem item;
  final VoidCallback onTap;
  final VoidCallback onDone;

  @override
  State<TpToast> createState() => _TpToastState();
}

class _TpToastState extends State<TpToast> with SingleTickerProviderStateMixin {
  late final AnimationController _c = AnimationController(
    vsync: this,
    duration: const Duration(seconds: 3),
  );
  bool _shown = false;

  @override
  void initState() {
    super.initState();
    _c.addStatusListener((s) {
      if (s == AnimationStatus.completed && mounted) {
        setState(() => _shown = false);
        Future.delayed(const Duration(milliseconds: 450), () {
          if (mounted) widget.onDone();
        });
      }
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      setState(() => _shown = true);
      _c.forward();
    });
  }

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final it = widget.item;
    return AnimatedSlide(
      offset: _shown ? Offset.zero : const Offset(0, -1.8),
      duration: const Duration(milliseconds: 480),
      curve: Curves.easeOutCubic,
      child: AnimatedOpacity(
        opacity: _shown ? 1 : 0,
        duration: const Duration(milliseconds: 300),
        child: TpPressable(
          onTap: widget.onTap,
          scale: .97,
          child: TpGlass(
            radius: 30,
            blur: 22,
            child: Stack(
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 14, 16, 22),
                  child: Row(
                    children: [
                      Container(
                        width: 46,
                        height: 46,
                        decoration: BoxDecoration(
                          color: _w(.14),
                          borderRadius: BorderRadius.circular(16),
                        ),
                        child: Icon(_kindIcon(it.kind)),
                      ),
                      const SizedBox(width: 14),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            const Text(
                              'Selesai diunduh',
                              style: TextStyle(
                                fontWeight: FontWeight.w800,
                                fontSize: 16,
                              ),
                            ),
                            Text(
                              it.name,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(
                                color: Color(0xFFD5D7DD),
                                fontSize: 13,
                              ),
                            ),
                          ],
                        ),
                      ),
                      const Icon(Icons.chevron_right_rounded),
                    ],
                  ),
                ),
                Positioned(
                  left: 22,
                  right: 22,
                  bottom: 9,
                  height: 3,
                  child: AnimatedBuilder(
                    animation: _c,
                    builder: (context, _) => CustomPaint(
                      painter: _RgbLinePainter(_c.value),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _RgbLinePainter extends CustomPainter {
  _RgbLinePainter(this.t);
  final double t;

  @override
  void paint(Canvas canvas, Size size) {
    final rect = Offset.zero & size;
    final r = size.height / 2;
    final w = size.width * (1 - t);
    if (w < r * 2) return;
    final paint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeCap = StrokeCap.round
      ..strokeWidth = size.height
      ..shader = const LinearGradient(
        colors: [Color(0xFFFF3B3B), Color(0xFF34FF7A), Color(0xFF3B8BFF)],
      ).createShader(rect);
    canvas.drawLine(Offset(r, r), Offset(w - r, r), paint);
  }

  @override
  bool shouldRepaint(_RgbLinePainter old) => old.t != t;
}

// ===========================================================================
// Pustaka: pilih cara memutar (di aplikasi / aplikasi lain) + pemutar
// ===========================================================================

Future<void> openItemSheet(BuildContext host, LibItem item) {
  return showModalBottomSheet<void>(
    context: host,
    backgroundColor: Colors.transparent,
    barrierColor: const Color(0x99000000),
    isScrollControlled: true,
    builder: (_) => _ItemSheet(item: item, host: host),
  );
}

class _SheetFrame extends StatelessWidget {
  const _SheetFrame({required this.child});
  final Widget child;

  @override
  Widget build(BuildContext context) {
    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(12, 0, 12, 12),
        child: CustomPaint(
          foregroundPainter: _EdgePainter(32, 0),
          child: Container(
            padding: const EdgeInsets.all(20),
            decoration: BoxDecoration(
              color: const Color(0xF2101114),
              borderRadius: BorderRadius.circular(32),
            ),
            child: child,
          ),
        ),
      ),
    );
  }
}

class _ItemSheet extends StatefulWidget {
  const _ItemSheet({required this.item, required this.host});
  final LibItem item;
  final BuildContext host;

  @override
  State<_ItemSheet> createState() => _ItemSheetState();
}

class _ItemSheetState extends State<_ItemSheet> {
  String _err = '';

  Future<void> _external() async {
    try {
      await _native.invokeMethod<bool>('open', {
        'uri': widget.item.uri,
        'mime': widget.item.mime,
      });
      if (mounted) Navigator.of(context).pop();
    } catch (e) {
      if (mounted) setState(() => _err = 'Tidak bisa membuka: $e');
    }
  }

  @override
  Widget build(BuildContext context) {
    final item = widget.item;
    return _SheetFrame(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Container(
                width: 52,
                height: 52,
                decoration: BoxDecoration(
                  color: _w(.10),
                  borderRadius: BorderRadius.circular(18),
                ),
                child: Icon(_kindIcon(item.kind), size: 26),
              ),
              const SizedBox(width: 14),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      item.name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        fontSize: 17,
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                    Text(
                      'Download/${item.folder}',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(color: _muted, fontSize: 13),
                    ),
                  ],
                ),
              ),
            ],
          ),
          const _Caption('Putar dengan'),
          TpButton(
            label: 'Putar di Toolbox',
            icon: Icons.play_circle_rounded,
            onTap: () {
              Navigator.of(context).pop();
              showModalBottomSheet<void>(
                context: widget.host,
                backgroundColor: Colors.transparent,
                barrierColor: const Color(0x99000000),
                isScrollControlled: true,
                builder: (_) => _PlayerSheet(item: item),
              );
            },
          ),
          const SizedBox(height: 12),
          TpButton(
            label: 'Pilih aplikasi lain',
            icon: Icons.open_in_new_rounded,
            onTap: _external,
          ),
          TpReveal(
            show: _err.isNotEmpty,
            child: Padding(
              padding: const EdgeInsets.only(top: 12, left: 4),
              child: Text(_err, style: const TextStyle(color: _muted)),
            ),
          ),
        ],
      ),
    );
  }
}

class _PlayerSheet extends StatefulWidget {
  const _PlayerSheet({required this.item});
  final LibItem item;

  @override
  State<_PlayerSheet> createState() => _PlayerSheetState();
}

class _PlayerSheetState extends State<_PlayerSheet> {
  VideoPlayerController? _c;
  bool _ready = false;
  String _err = '';

  @override
  void initState() {
    super.initState();
    _init();
  }

  Future<void> _init() async {
    try {
      final f = File(widget.item.path);
      if (!await f.exists()) {
        throw Exception('File tidak ditemukan di ${widget.item.path}');
      }
      final c = VideoPlayerController.file(f);
      _c = c;
      await c.initialize();
      c.addListener(() {
        if (mounted) setState(() {});
      });
      await c.play();
      if (mounted) setState(() => _ready = true);
    } catch (e) {
      if (mounted) setState(() => _err = 'Tidak bisa memutar di aplikasi: $e');
    }
  }

  @override
  void dispose() {
    _c?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final item = widget.item;
    final v = _c?.value;
    final dur = (v?.duration.inMilliseconds ?? 0).toDouble();
    final pos = _cl((v?.position.inMilliseconds ?? 0).toDouble(), 0, dur);
    final playing = v?.isPlaying ?? false;
    final isVideo = item.kind == 'video';
    var ratio = v?.aspectRatio ?? .56;
    if (ratio <= 0) ratio = .56;

    return _SheetFrame(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            item.name,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w800),
          ),
          const SizedBox(height: 14),
          if (isVideo && _ready)
            Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxHeight: 340),
                child: AspectRatio(
                  aspectRatio: ratio,
                  child: ClipRRect(
                    borderRadius: BorderRadius.circular(22),
                    child: VideoPlayer(_c!),
                  ),
                ),
              ),
            )
          else
            Container(
              height: 130,
              decoration: BoxDecoration(
                color: _w(.07),
                borderRadius: BorderRadius.circular(22),
              ),
              alignment: Alignment.center,
              child: _err.isEmpty && !_ready
                  ? const CircularProgressIndicator(strokeWidth: 2)
                  : Icon(_kindIcon(item.kind), size: 56),
            ),
          if (_err.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 10),
              child: Text(_err, style: const TextStyle(color: _muted)),
            ),
          const SizedBox(height: 6),
          SliderTheme(
            data: SliderTheme.of(context).copyWith(
              activeTrackColor: Colors.white,
              inactiveTrackColor: _w(.20),
              thumbColor: Colors.white,
              overlayColor: _w(.12),
              trackHeight: 3,
            ),
            child: Slider(
              value: pos,
              min: 0,
              max: dur <= 0 ? 1 : dur,
              onChanged: dur <= 0
                  ? null
                  : (x) => _c?.seekTo(Duration(milliseconds: x.round())),
            ),
          ),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 8),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Text(_fmt(Duration(milliseconds: pos.round())),
                    style: const TextStyle(color: _muted, fontSize: 12.5)),
                Text(_fmt(Duration(milliseconds: dur.round())),
                    style: const TextStyle(color: _muted, fontSize: 12.5)),
              ],
            ),
          ),
          const SizedBox(height: 12),
          TpButton(
            label: playing ? 'Jeda' : 'Putar',
            icon: playing ? Icons.pause_rounded : Icons.play_arrow_rounded,
            onTap: _ready
                ? () {
                    if (playing) {
                      _c?.pause();
                    } else {
                      _c?.play();
                    }
                  }
                : null,
          ),
          const SizedBox(height: 12),
          TpButton(
            label: 'Tutup',
            onTap: () => Navigator.of(context).pop(),
          ),
        ],
      ),
    );
  }
}

// ===========================================================================
// Halaman
// ===========================================================================

class HomePage extends StatefulWidget {
  const HomePage({
    super.key,
    required this.items,
    required this.onSaved,
    required this.onOpen,
  });
  final List<LibItem> items;
  final void Function(LibItem item) onSaved;
  final void Function(LibItem item) onOpen;

  @override
  State<HomePage> createState() => _HomePageState();
}

class _HomePageState extends State<HomePage> {
  final _ttKey = GlobalKey<_TikTokCardState>();

  void openTikTok() {
    _ttKey.currentState?.expand();
    Future.delayed(const Duration(milliseconds: 160), () {
      final c = _ttKey.currentContext;
      if (mounted && c != null) {
        Scrollable.ensureVisible(
          c,
          alignment: .12,
          duration: const Duration(milliseconds: 500),
          curve: Curves.easeOutCubic,
        );
      }
    });
  }

  Widget _tiles() {
    return Column(
      children: [
        Row(
          children: [
            Expanded(
              child: _ToolTile(
                icon: Icons.music_note_rounded,
                label: 'TikTok',
                onTap: openTikTok,
              ),
            ),
            const SizedBox(width: 10),
            const Expanded(
              child: _ToolTile(
                icon: Icons.camera_alt_rounded,
                label: 'Instagram',
                soon: true,
              ),
            ),
          ],
        ),
        const SizedBox(height: 10),
        const Row(
          children: [
            Expanded(
              child: _ToolTile(
                icon: Icons.play_arrow_rounded,
                label: 'YouTube',
                soon: true,
              ),
            ),
            SizedBox(width: 10),
            Expanded(
              child: _ToolTile(
                icon: Icons.image_rounded,
                label: 'Edit Gambar',
                soon: true,
              ),
            ),
          ],
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final now = DateTime.now();
    final count = widget.items
        .where((e) =>
            e.time.year == now.year &&
            e.time.month == now.month &&
            e.time.day == now.day)
        .length;
    final shown = math.min(widget.items.length, 12);

    return ListView(
      primary: false,
      padding: _pagePadding(context),
      children: [
        TpAppear(child: _Title(_greeting())),
        TpAppear(delay: 70, child: _tiles()),
        const SizedBox(height: 14),
        TpAppear(
          delay: 140,
          child: _Card(
            child: Row(
              children: [
                const TpFlame(size: 46),
                const SizedBox(width: 16),
                Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    AnimatedSwitcher(
                      duration: const Duration(milliseconds: 380),
                      transitionBuilder: (c, a) => FadeTransition(
                        opacity: a,
                        child: SlideTransition(
                          position: Tween<Offset>(
                            begin: const Offset(0, .4),
                            end: Offset.zero,
                          ).animate(a),
                          child: c,
                        ),
                      ),
                      child: Text(
                        '$count unduhan hari ini',
                        key: ValueKey(count),
                        style: const TextStyle(
                          fontSize: 18,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ),
                    const Text('Percikan', style: TextStyle(color: _muted)),
                  ],
                ),
              ],
            ),
          ),
        ),
        const TpAppear(
          delay: 210,
          child: Padding(
            padding: EdgeInsets.fromLTRB(4, 14, 0, 12),
            child: Text(
              'Downloader',
              style: TextStyle(fontSize: 24, fontWeight: FontWeight.w800),
            ),
          ),
        ),
        TpAppear(
          delay: 280,
          child: TikTokCard(key: _ttKey, onSaved: widget.onSaved),
        ),
        TpReveal(
          show: widget.items.isNotEmpty,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Padding(
                padding: EdgeInsets.fromLTRB(4, 14, 0, 12),
                child: Text(
                  'Lanjutkan',
                  style: TextStyle(fontSize: 24, fontWeight: FontWeight.w800),
                ),
              ),
              SizedBox(
                height: 140,
                child: ListView.separated(
                  scrollDirection: Axis.horizontal,
                  itemCount: shown,
                  separatorBuilder: (_, __) => const SizedBox(width: 12),
                  itemBuilder: (_, i) {
                    final it = widget.items[i];
                    return TpPressable(
                      onTap: () => widget.onOpen(it),
                      child: Container(
                        width: 130,
                        padding: const EdgeInsets.all(14),
                        decoration: BoxDecoration(
                          borderRadius: BorderRadius.circular(26),
                          border: Border.all(color: _w(.08)),
                          gradient: LinearGradient(
                            begin: Alignment.topLeft,
                            end: Alignment.bottomRight,
                            colors: [
                              _w(.16 - (i % 3) * .035),
                              const Color(0xE60E0F12),
                            ],
                          ),
                        ),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          mainAxisAlignment: MainAxisAlignment.spaceBetween,
                          children: [
                            Icon(_kindIcon(it.kind), size: 28),
                            Text(
                              it.name,
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                          ],
                        ),
                      ),
                    );
                  },
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }
}

class _ToolTile extends StatelessWidget {
  const _ToolTile({
    required this.icon,
    required this.label,
    this.onTap,
    this.soon = false,
  });
  final IconData icon;
  final String label;
  final VoidCallback? onTap;
  final bool soon;

  @override
  Widget build(BuildContext context) {
    return Opacity(
      opacity: soon ? .5 : 1,
      child: TpPressable(
        onTap: soon ? null : onTap,
        child: SizedBox(
          height: 64,
          child: CustomPaint(
            foregroundPainter: _EdgePainter(22, 0),
            child: ClipRRect(
              borderRadius: BorderRadius.circular(22),
              child: Container(
                color: _cardColor,
                child: Row(
                  children: [
                    Container(
                      width: 56,
                      color: _w(.08),
                      alignment: Alignment.center,
                      child: Icon(icon, size: 28),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Text(
                        label,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          fontSize: 16,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class SearchPage extends StatefulWidget {
  const SearchPage({super.key, required this.onOpenTikTok});
  final VoidCallback onOpenTikTok;

  @override
  State<SearchPage> createState() => _SearchPageState();
}

class _SearchPageState extends State<SearchPage> {
  String _q = '';

  @override
  Widget build(BuildContext context) {
    final q = _q.toLowerCase().trim();
    final hit = q.isNotEmpty && 'tiktok downloader video musik'.contains(q);

    return ListView(
      primary: false,
      padding: _pagePadding(context),
      children: [
        const TpAppear(child: _Title('Cari')),
        TpAppear(
          delay: 70,
          child: TextField(
            onChanged: (v) => setState(() => _q = v),
            decoration: _fieldDeco('Cari tools...', icon: Icons.search_rounded),
          ),
        ),
        const SizedBox(height: 14),
        TpReveal(
          show: hit,
          child: TpPressable(
            onTap: widget.onOpenTikTok,
            child: const _Card(
              padding: EdgeInsets.zero,
              child: ListTile(
                leading: Icon(Icons.music_note_rounded),
                title: Text('TikTok Downloader'),
                subtitle: Text('Video, musik, cover + musik'),
              ),
            ),
          ),
        ),
        TpReveal(
          show: q.isNotEmpty && !hit,
          child: const Text(
            'Tidak ditemukan.',
            style: TextStyle(color: _muted),
          ),
        ),
      ],
    );
  }
}

class LibraryPage extends StatelessWidget {
  const LibraryPage({super.key, required this.items, required this.onOpen});
  final List<LibItem> items;
  final void Function(LibItem item) onOpen;

  @override
  Widget build(BuildContext context) {
    return ListView(
      primary: false,
      padding: _pagePadding(context),
      children: [
        const TpAppear(child: _Title('Pustaka')),
        const TpAppear(
          delay: 60,
          child: Padding(
            padding: EdgeInsets.only(bottom: 12),
            child: Text(
              'Ketuk untuk memilih cara memutar',
              style: TextStyle(color: _muted),
            ),
          ),
        ),
        if (items.isEmpty)
          const TpAppear(
            delay: 120,
            child: _Card(
              padding: EdgeInsets.zero,
              child: ListTile(title: Text('Belum ada unduhan.')),
            ),
          )
        else
          for (var i = 0; i < items.length; i++)
            TpPressable(
              onTap: () => onOpen(items[i]),
              child: _Card(
                padding: EdgeInsets.zero,
                child: ListTile(
                  leading: Icon(_kindIcon(items[i].kind)),
                  title: Text(
                    items[i].name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                  subtitle: Text(
                    'Download/${items[i].folder}',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                  trailing: const Icon(Icons.play_circle_outline_rounded),
                ),
              ),
            ),
      ],
    );
  }
}

class MePage extends StatelessWidget {
  const MePage({super.key});

  @override
  Widget build(BuildContext context) {
    return ListView(
      primary: false,
      padding: _pagePadding(context),
      children: const [
        TpAppear(child: _Title('Kamu')),
        TpAppear(
          delay: 70,
          child: _Card(
            padding: EdgeInsets.zero,
            child: Column(
              children: [
                ListTile(
                  title: Text('Toolbox v1.4 (Flutter native)'),
                  subtitle:
                      Text('Tanpa WebView, tanpa HTML. UI digambar Flutter.'),
                ),
                ListTile(
                  title: Text('Geser navbar untuk pindah menu'),
                  subtitle: Text(
                    'Scroll turun: navbar mengecil. Tap untuk membesar.',
                  ),
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }
}

// ===========================================================================
// TikTok downloader (API tikwm) + FFmpeg
// ===========================================================================

class TikTokCard extends StatefulWidget {
  const TikTokCard({super.key, required this.onSaved});
  final void Function(LibItem item) onSaved;

  @override
  State<TikTokCard> createState() => _TikTokCardState();
}

class _TikTokCardState extends State<TikTokCard> {
  final _url = TextEditingController();
  final _wmText = TextEditingController();

  bool _open = false;
  bool _checking = false;
  bool _downloading = false;
  double? _progress;
  String _status = '';
  Map<String, dynamic>? _d;
  int _mode = -1; // 0 video, 1 musik, 2 cover + musik
  int _wm = -1; // 0 tanpa, 1 TikTok, 2 custom

  bool get _busy => _checking || _downloading;

  bool get _canDownload {
    if (_d == null) return false;
    if (_mode == 1 || _mode == 2) return true;
    if (_mode != 0) return false;
    if (_wm == 0 || _wm == 1) return true;
    return _wm == 2 && _wmText.text.trim().isNotEmpty;
  }

  void expand() {
    if (!_open) setState(() => _open = true);
  }

  @override
  void dispose() {
    _url.dispose();
    _wmText.dispose();
    super.dispose();
  }

  String _abs(Object? u) {
    final s = (u ?? '').toString();
    return s.startsWith('/') ? 'https://www.tikwm.com$s' : s;
  }

  Future<void> _check() async {
    final u = _url.text.trim();
    if (u.isEmpty) {
      setState(() => _status = 'Masukkan link dulu.');
      return;
    }
    setState(() {
      _checking = true;
      _progress = null;
      _status = 'Mengambil data...';
      _d = null;
      _mode = -1;
      _wm = -1;
    });
    try {
      final r = await http
          .get(Uri.parse(
              'https://www.tikwm.com/api/?hd=1&url=${Uri.encodeComponent(u)}'))
          .timeout(const Duration(seconds: 25));
      final j = jsonDecode(r.body) as Map<String, dynamic>;
      if (j['code'] != 0) {
        throw Exception((j['msg'] ?? 'Link tidak valid').toString());
      }
      if (!mounted) return;
      setState(() {
        _d = j['data'] as Map<String, dynamic>;
        _status = '';
      });
    } catch (e) {
      if (mounted) setState(() => _status = 'Gagal: $e');
    } finally {
      if (mounted) {
        setState(() => _checking = false);
        // Keyboard ditutup SETELAH hasil tampil, supaya halaman tidak melompat.
        FocusManager.instance.primaryFocus?.unfocus();
      }
    }
  }

  Future<File> _fetchTo(String url, String name) async {
    if (url.isEmpty) throw Exception('Link media kosong');
    final client = http.Client();
    try {
      final res = await client
          .send(http.Request('GET', Uri.parse(url)))
          .timeout(const Duration(seconds: 30));
      if (res.statusCode != 200) throw Exception('HTTP ${res.statusCode}');
      final dir = await getTemporaryDirectory();
      final f = File('${dir.path}/$name');
      final sink = f.openWrite();
      final total = res.contentLength ?? 0;
      var got = 0;
      await for (final chunk in res.stream) {
        sink.add(chunk);
        got += chunk.length;
        if (total > 0 && mounted) {
          final p = got / total;
          if ((p - (_progress ?? 0)).abs() >= .01) {
            setState(() => _progress = p);
          }
        }
      }
      await sink.close();
      return f;
    } finally {
      client.close();
    }
  }

  Future<String> _fontPath() async {
    final dir = await getTemporaryDirectory();
    final f = File('${dir.path}/wm.ttf');
    if (!await f.exists()) {
      final data = await rootBundle.load('assets/fonts/wm.ttf');
      await f.writeAsBytes(
        data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes),
      );
    }
    return f.path;
  }

  Future<void> _ffmpeg(List<String> args) async {
    final session = await FFmpegKit.executeWithArguments(args);
    final rc = await session.getReturnCode();
    if (rc == null || rc.getValue() != 0) {
      final out = (await session.getOutput()) ?? '';
      final tail = out.length > 240 ? out.substring(out.length - 240) : out;
      throw Exception('FFmpeg gagal: $tail');
    }
  }

  Future<LibItem> _save(
    File f,
    String sub,
    String name,
    String mime,
    String kind,
  ) async {
    final r = await _native.invokeMapMethod<String, String>('save', {
      'path': f.path,
      'sub': sub,
      'name': name,
      'mime': mime,
    });
    return LibItem(
      name: name,
      path: r?['path'] ?? '',
      uri: r?['uri'] ?? '',
      kind: kind,
      folder: sub,
    );
  }

  Future<void> _download() async {
    final d = _d;
    if (d == null || !_canDownload) return;
    final id = (d['id'] ?? DateTime.now().millisecondsSinceEpoch).toString();
    setState(() {
      _downloading = true;
      _progress = 0;
      _status = 'Mengunduh...';
    });
    try {
      final tmp = await getTemporaryDirectory();
      final LibItem item;
      if (_mode == 0 && _wm == 2) {
        // Video + watermark custom (teks) lewat FFmpeg.
        final inF = await _fetchTo(_abs(d['hdplay'] ?? d['play']), 'in-$id.mp4');
        if (mounted) {
          setState(() {
            _progress = null;
            _status = 'Memasang watermark (FFmpeg)...';
          });
        }
        final font = await _fontPath();
        final txt = File('${tmp.path}/wm-$id.txt');
        await txt.writeAsString(_wmText.text.trim());
        final name = 'tiktok-custom-$id.mp4';
        final out = '${tmp.path}/$name';
        await _ffmpeg([
          '-y',
          '-i',
          inF.path,
          '-vf',
          'drawtext=fontfile=$font:textfile=${txt.path}:fontcolor=white@0.85:'
              'fontsize=h/24:x=w-tw-28:y=h-th-40:shadowcolor=black@0.7:'
              'shadowx=2:shadowy=2',
          '-c:v',
          'libx264',
          '-preset',
          'ultrafast',
          '-crf',
          '24',
          '-pix_fmt',
          'yuv420p',
          '-c:a',
          'copy',
          out,
        ]);
        item = await _save(
            File(out), 'Toolpack/TikTok/Video', name, 'video/mp4', 'video');
      } else if (_mode == 0) {
        final wm = _wm == 1;
        final src = wm ? _abs(d['wmplay']) : _abs(d['hdplay'] ?? d['play']);
        final name = wm ? 'tiktok-wm-$id.mp4' : 'tiktok-$id.mp4';
        final f = await _fetchTo(src, name);
        item = await _save(
            f, 'Toolpack/TikTok/Video', name, 'video/mp4', 'video');
      } else if (_mode == 1) {
        final name = 'tiktok-$id.mp3';
        final f = await _fetchTo(_abs(d['music']), name);
        item = await _save(
            f, 'Toolpack/TikTok/Musik', name, 'audio/mpeg', 'audio');
      } else {
        // Cover + Musik -> satu video (gambar diam + audio) lewat FFmpeg.
        final cover = await _fetchTo(_abs(d['cover']), 'cover-$id.jpg');
        _progress = 0;
        final music = await _fetchTo(_abs(d['music']), 'music-$id.mp3');
        if (mounted) {
          setState(() {
            _progress = null;
            _status = 'Menggabungkan cover + musik (FFmpeg)...';
          });
        }
        final name = 'tiktok-$id-cover-musik.mp4';
        final out = '${tmp.path}/$name';
        await _ffmpeg([
          '-y',
          '-loop',
          '1',
          '-framerate',
          '2',
          '-i',
          cover.path,
          '-i',
          music.path,
          '-c:v',
          'libx264',
          '-tune',
          'stillimage',
          '-preset',
          'ultrafast',
          '-crf',
          '28',
          '-vf',
          'scale=trunc(iw/2)*2:trunc(ih/2)*2',
          '-pix_fmt',
          'yuv420p',
          '-r',
          '24',
          '-c:a',
          'aac',
          '-b:a',
          '192k',
          '-shortest',
          out,
        ]);
        item = await _save(File(out), 'Toolpack/TikTok/Cover-Musik', name,
            'video/mp4', 'video');
      }
      widget.onSaved(item);
      if (mounted) setState(() => _status = 'Selesai ✓ Download/${item.folder}');
    } catch (e) {
      if (mounted) setState(() => _status = 'Gagal: $e');
    } finally {
      if (mounted) {
        setState(() {
          _downloading = false;
          _progress = null;
        });
      }
    }
  }

  Widget _header() {
    return TpPressable(
      onTap: () => setState(() => _open = !_open),
      scale: .98,
      child: Row(
        children: [
          Container(
            width: 58,
            height: 58,
            decoration: BoxDecoration(
              color: _w(.08),
              borderRadius: BorderRadius.circular(18),
              border: Border.all(color: _w(.10)),
            ),
            child: const Icon(Icons.music_note_rounded, size: 28),
          ),
          const SizedBox(width: 16),
          const Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'TikTok Downloader',
                  style: TextStyle(fontSize: 18, fontWeight: FontWeight.w700),
                ),
                Text(
                  'Video, musik, cover + musik',
                  style: TextStyle(color: _muted),
                ),
              ],
            ),
          ),
          AnimatedRotation(
            turns: _open ? .5 : 0,
            duration: const Duration(milliseconds: 420),
            curve: Curves.easeOutCubic,
            child: const Icon(Icons.keyboard_arrow_down_rounded, size: 30),
          ),
        ],
      ),
    );
  }

  Widget _body() {
    final d = _d;
    final author =
        (d?['author'] as Map<String, dynamic>?)?['unique_id'] ?? '';
    final title = (d?['title'] ?? '(tanpa judul)').toString();

    return Padding(
      padding: const EdgeInsets.only(top: 18),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          TextField(
            controller: _url,
            readOnly: _busy,
            keyboardType: TextInputType.url,
            decoration: _fieldDeco('Tempel link TikTok di sini'),
          ),
          const SizedBox(height: 14),
          TpButton(
            label: 'Cek Link',
            busy: _checking,
            onTap: _busy ? null : _check,
          ),
          TpReveal(
            show: _busy && _progress != null,
            child: Padding(
              padding: const EdgeInsets.only(top: 14),
              child: ClipRRect(
                borderRadius: BorderRadius.circular(6),
                child: LinearProgressIndicator(value: _progress, minHeight: 4),
              ),
            ),
          ),
          TpReveal(
            show: _status.isNotEmpty,
            child: Padding(
              padding: const EdgeInsets.only(top: 12, left: 4),
              child: Text(_status, style: const TextStyle(color: _muted)),
            ),
          ),
          TpReveal(
            show: d != null,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                const SizedBox(height: 18),
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    ClipRRect(
                      borderRadius: BorderRadius.circular(18),
                      child: SizedBox(
                        width: 86,
                        height: 115,
                        child: d == null
                            ? const SizedBox()
                            : Image.network(
                                _abs(d['cover']),
                                fit: BoxFit.cover,
                                errorBuilder: (_, __, ___) =>
                                    Container(color: _w(.08)),
                              ),
                      ),
                    ),
                    const SizedBox(width: 14),
                    Expanded(
                      child: Text(
                        '$title — @$author',
                        maxLines: 5,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          color: Color(0xFFC9CBD2),
                          fontSize: 15,
                          height: 1.35,
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 16),
                TpChoice(
                  labels: const ['Video', 'Musik', 'Cover + Musik'],
                  index: _mode,
                  onChanged: (i) => setState(() {
                    _mode = i;
                    if (i != 0) _wm = -1;
                  }),
                ),
                TpReveal(
                  show: _mode == 0,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      const _Caption('Opsi video · watermark'),
                      TpChoice(
                        labels: const ['Tanpa', 'TikTok', 'Custom'],
                        index: _wm,
                        onChanged: (i) => setState(() => _wm = i),
                      ),
                      TpReveal(
                        show: _wm == 2,
                        child: Padding(
                          padding: const EdgeInsets.only(top: 12),
                          child: TextField(
                            controller: _wmText,
                            onChanged: (_) => setState(() {}),
                            decoration: _fieldDeco('Teks watermark custom'),
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
                TpReveal(
                  show: _mode == 2,
                  child: const Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      _Caption('Opsi cover'),
                      Padding(
                        padding: EdgeInsets.only(left: 6),
                        child: Text(
                          'Cover asli digabung dengan musik menjadi satu video.',
                          style: TextStyle(color: _muted, fontSize: 13),
                        ),
                      ),
                    ],
                  ),
                ),
                TpReveal(
                  show: _canDownload,
                  child: Padding(
                    padding: const EdgeInsets.only(top: 18),
                    child: TpButton(
                      label: 'Download',
                      icon: Icons.download_rounded,
                      busy: _downloading,
                      onTap: _busy ? null : _download,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return _Card(
      child: AnimatedSize(
        duration: const Duration(milliseconds: 480),
        curve: Curves.easeOutCubic,
        alignment: Alignment.topCenter,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            _header(),
            if (_open) _body(),
          ],
        ),
      ),
    );
  }
}
