import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;
import 'dart:ui' show ImageFilter;

import 'package:audioplayers/audioplayers.dart' as ap;
import 'package:ffmpeg_kit_flutter_new_min_gpl/ffmpeg_kit.dart';
import 'package:flutter/cupertino.dart' show CupertinoSlider, CupertinoSwitch;
import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart' show Ticker;
import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;
import 'package:image_picker/image_picker.dart';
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

  String get mime {
    final n = name.toLowerCase();
    if (n.endsWith('.m4a')) return 'audio/mp4';
    if (n.endsWith('.mp3')) return 'audio/mpeg';
    if (n.endsWith('.mp4')) return 'video/mp4';
    return kind == 'video'
        ? 'video/mp4'
        : (kind == 'audio' ? 'audio/mpeg' : 'image/jpeg');
  }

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
// Edit suara & video (ditulis sendiri; diproses FFmpeg)
// ===========================================================================

class _SoundStyle {
  const _SoundStyle(this.name, this.desc, this.speed, this.pitch, this.fx);
  final String name;
  final String desc;
  final double speed; // kecepatan putar (video ikut menyesuaikan)
  final double pitch; // rasio nada
  final List<String> fx; // filter efek FFmpeg tambahan
}

const _styles = <_SoundStyle>[
  _SoundStyle('Normal', 'Lagu asli', 1.0, 1.0, []),
  _SoundStyle('Sped up', 'Lebih cepat dan tinggi', 1.25, 1.25, []),
  _SoundStyle('Slowed + reverb', 'Lebih lambat dan rendah, dengan gema', .85,
      .85, ['aecho=0.8:0.9:70|140|220:0.4|0.3|0.2']),
  _SoundStyle('Nightcore', 'Jauh lebih cepat dan tinggi', 1.35, 1.35, []),
  _SoundStyle('Lo-fi', 'Hangat, lembut, sedikit lambat', .95, .95,
      ['highpass=f=70', 'lowpass=f=4500', 'aecho=0.7:0.6:30:0.12']),
  _SoundStyle('8D', 'Suara berputar di sekitar kepala. Pakai headphone.', 1.0,
      1.0, ['apulsator=hz=0.15', 'aecho=0.8:0.88:40:0.2']),
  _SoundStyle('Konser', 'Seperti di aula besar', 1.0, 1.0,
      ['aecho=0.8:0.88:90|160|260:0.45|0.35|0.25', 'bass=g=2']),
];

class _Opt {
  const _Opt(this.name, this.desc);
  final String name;
  final String desc;
}

const _looks = <_Opt>[
  _Opt('Normal', 'Warna asli'),
  _Opt('Panas', 'Nuansa hangat, kemerahan'),
  _Opt('Dingin', 'Nuansa sejuk, kebiruan'),
  _Opt('Hitam putih', 'Tanpa warna'),
];

List<String> _atempo(double f) {
  final out = <String>[];
  if ((f - 1).abs() < .0005) return out;
  var r = f;
  while (r < 0.5) {
    out.add('atempo=0.5');
    r /= 0.5;
  }
  while (r > 2.0) {
    out.add('atempo=2.0');
    r /= 2.0;
  }
  out.add('atempo=${r.toStringAsFixed(4)}');
  return out;
}

class EditSpec extends ChangeNotifier {
  int style = 0;
  double tempo = 1.0;
  double semis = 0;
  int look = 0;
  double volume = 1.0; // 0.0 - 3.0 (100% = asli)
  double bass = 0; // dB, -10 .. +15

  bool get soundChanged =>
      style != 0 ||
      (tempo - 1).abs() > .001 ||
      semis.abs() > .001 ||
      (volume - 1).abs() > .004 ||
      bass.abs() > .04;
  bool get lookChanged => look != 0;
  bool get changed => soundChanged || lookChanged;

  /// Kecepatan total (gaya x tempo). Video dipercepat/diperlambat sama persis.
  double get speed => _styles[style].speed * tempo;
  double get pitch =>
      _styles[style].pitch * math.pow(2, semis / 12).toDouble();

  void update({
    int? style,
    double? tempo,
    double? semis,
    int? look,
    double? volume,
    double? bass,
  }) {
    if (style != null) this.style = style;
    if (tempo != null) this.tempo = tempo;
    if (semis != null) this.semis = semis;
    if (look != null) this.look = look;
    if (volume != null) this.volume = volume;
    if (bass != null) this.bass = bass;
    notifyListeners();
  }

  void resetTempo() {
    tempo = 1.0;
    semis = 0;
    volume = 1.0;
    bass = 0;
    notifyListeners();
  }

  void resetAll() {
    style = 0;
    tempo = 1.0;
    semis = 0;
    look = 0;
    volume = 1.0;
    bass = 0;
    notifyListeners();
  }

  /// Rantai filter audio: nada & kecepatan (asetrate + atempo), lalu efek gaya.
  String? audioFilter() {
    final st = _styles[style];
    final parts = <String>[];
    final pt = pitch;
    final sp = speed;
    if ((pt - 1).abs() > .0005 || (sp - 1).abs() > .0005) {
      parts.add('aresample=44100');
      if ((pt - 1).abs() > .0005) {
        parts.add('asetrate=${(44100 * pt).round()}');
        parts.add('aresample=44100');
      }
      parts.addAll(_atempo(sp / pt));
    }
    parts.addAll(st.fx);
    if (bass.abs() > .04) parts.add('bass=g=${bass.toStringAsFixed(1)}');
    if ((volume - 1).abs() > .004) {
      parts.add('volume=${volume.toStringAsFixed(2)}');
      if (volume > 1) parts.add('alimiter=limit=0.95');
    }
    return parts.isEmpty ? null : parts.join(',');
  }

  String? lookFilter() {
    switch (look) {
      case 1:
        return 'colorbalance=rs=0.14:gs=0.03:bs=-0.14:rm=0.10:bm=-0.10,'
            'eq=saturation=1.12';
      case 2:
        return 'colorbalance=rs=-0.12:bs=0.16:rm=-0.08:bm=0.12,'
            'eq=saturation=1.05';
      case 3:
        return 'hue=s=0';
      default:
        return null;
    }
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

/// Latar statis (dipakai kaca untuk sampling): abu-abu hangat + semburat
/// warna waktu di atas. Bagian yang beranimasi ada di [TpFireGlow].
class TpBackdrop extends StatelessWidget {
  const TpBackdrop({super.key, required this.now});
  final DateTime now;

  @override
  Widget build(BuildContext context) {
    final c = _skyColor(now);
    return Stack(
      fit: StackFit.expand,
      children: [
        const DecoratedBox(
          decoration: BoxDecoration(
            gradient: LinearGradient(
              begin: Alignment.topCenter,
              end: Alignment.bottomCenter,
              colors: [Color(0xFF45443F), Color(0xFF2F2E2B), Color(0xFF1F1E1C)],
              stops: [0, .55, 1],
            ),
          ),
        ),
        FractionallySizedBox(
          alignment: Alignment.topCenter,
          heightFactor: .30,
          child: DecoratedBox(
            decoration: BoxDecoration(
              gradient: LinearGradient(
                begin: Alignment.topCenter,
                end: Alignment.bottomCenter,
                colors: [c.withAlpha(110), c.withAlpha(0)],
              ),
            ),
          ),
        ),
      ],
    );
  }
}

/// Cahaya warna-waktu yang bergerak pelan seperti api: satu sisi menyala
/// saat sisi lain memudar. Hanya gradasi radial (lembut/buram, tanpa filter
/// blur) dan diperbarui ~15x per detik supaya ringan.
class TpFireGlow extends StatefulWidget {
  const TpFireGlow({super.key, required this.color});
  final Color color;

  @override
  State<TpFireGlow> createState() => _TpFireGlowState();
}

class _TpFireGlowState extends State<TpFireGlow>
    with SingleTickerProviderStateMixin {
  final ValueNotifier<double> _t = ValueNotifier<double>(0);
  late final Ticker _ticker;
  int _last = -1000;
  double _offset = 0; // supaya waktu lanjut mulus setelah dijeda

  void _syncPause() {
    if (_glowPaused.value) {
      if (_ticker.isActive) _ticker.stop();
    } else if (!_ticker.isActive) {
      _offset = _t.value;
      _last = -1000;
      _ticker.start();
    }
  }

  @override
  void initState() {
    super.initState();
    _ticker = createTicker((d) {
      final ms = d.inMilliseconds;
      if (ms - _last < 66) return;
      _last = ms;
      _t.value = _offset + ms / 1000.0;
    })
      ..start();
    _glowPaused.addListener(_syncPause);
  }

  @override
  void dispose() {
    _glowPaused.removeListener(_syncPause);
    _ticker.dispose();
    _t.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return IgnorePointer(
      child: RepaintBoundary(
        child: CustomPaint(
          size: Size.infinite,
          painter: _GlowPainter(_t, widget.color),
        ),
      ),
    );
  }
}

class _GlowPainter extends CustomPainter {
  _GlowPainter(this.t, this.color) : super(repaint: t);
  final ValueListenable<double> t;
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final time = t.value;
    final w = size.width;
    final h = size.height;

    void blob(Offset c, double r, double alpha) {
      final a = _cl(alpha, 0, 1);
      canvas.drawCircle(
        c,
        r,
        Paint()
          ..shader = RadialGradient(
            colors: [
              color.withAlpha((a * 255).round()),
              color.withAlpha(0),
            ],
          ).createShader(Rect.fromCircle(center: c, radius: r)),
      );
    }

    // Kiri dan kanan berlawanan fase: satu menyala, satu memudar.
    final l = .5 + .5 * math.sin(time * .75);
    final rr = .5 + .5 * math.sin(time * .75 + math.pi);
    final flick = 1 + .07 * math.sin(time * 6.1) * math.sin(time * 2.3);

    blob(
      Offset(w * (.05 + .05 * math.sin(time * .5)),
          h * (.10 + .03 * math.sin(time * .9))),
      w * .85,
      (.06 + .36 * l) * flick,
    );
    blob(
      Offset(w * (.97 - .05 * math.sin(time * .45 + 1)),
          h * (.18 + .03 * math.sin(time * .8 + 2))),
      w * .80,
      (.06 + .36 * rr) * flick,
    );
    // Cahaya lembut di bawah, bergerak sangat pelan.
    blob(
      Offset(w * (.5 + .18 * math.sin(time * .3)), h * 1.02),
      w * .95,
      .10 + .10 * (.5 + .5 * math.sin(time * .55 + 1.3)),
    );
  }

  @override
  bool shouldRepaint(_GlowPainter old) => old.color != color;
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
    _queueOf = () => _items;
    _savedHook = _saved;
    _buildPages();
    _clock = Timer.periodic(const Duration(minutes: 10), (_) {
      if (mounted) setState(() => _bg = TpBackdrop(now: DateTime.now()));
    });
    _Bk.load().then((_) {
      if (mounted) setState(_buildPages);
    });
    _Store.load().then((l) {
      if (mounted && l.isNotEmpty) {
        setState(() {
          _items.addAll(l);
          _buildPages();
        });
      }
      _scan();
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
      onEdit: _editItem,
      onRestore: _restoreItem,
    );
    _search = SearchPage(onOpenTikTok: _openTikTok);
    _lib = LibraryPage(
      items: _items,
      onOpen: _open,
      onEdit: _editItem,
      onRestore: _restoreItem,
      onRefresh: _scan,
    );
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

  void _editItem(LibItem it) => openEditor(context, it, onDone: _replaced);

  void _restoreItem(LibItem it) =>
      restoreOriginal(context, it, onDone: _replaced);

  /// File [old] diganti [neu] (menimpa) -> daftar diperbarui, tanpa duplikat.
  void _replaced(LibItem old, LibItem neu) {
    final i = _items.indexWhere((e) => e.uri == old.uri);
    if (i >= 0) {
      _items[i] = neu;
    } else {
      _items.insert(0, neu);
    }
    _Store.save(_items);
    setState(_buildPages);
  }

  /// Membaca isi folder Download/Toolpack (termasuk unduhan versi lama).
  Future<void> _scan() async {
    try {
      final raw = await _native.invokeMethod<List<dynamic>>('scan');
      if (raw == null) return;
      final found = <LibItem>[];
      for (final e in raw) {
        final m = Map<String, dynamic>.from(e as Map);
        final name = (m['name'] ?? '').toString();
        final mime = (m['mime'] ?? '').toString();
        final n = name.toLowerCase();
        var kind = mime.startsWith('video')
            ? 'video'
            : (mime.startsWith('audio')
                ? 'audio'
                : (mime.startsWith('image') ? 'image' : ''));
        if (kind.isEmpty) {
          kind = (n.endsWith('.mp3') || n.endsWith('.m4a') || n.endsWith('.aac'))
              ? 'audio'
              : ((n.endsWith('.jpg') || n.endsWith('.jpeg') || n.endsWith('.png'))
                  ? 'image'
                  : 'video');
        }
        found.add(LibItem(
          name: name,
          path: (m['path'] ?? '').toString(),
          uri: (m['uri'] ?? '').toString(),
          kind: kind,
          folder: (m['folder'] ?? '').toString(),
          time: DateTime.fromMillisecondsSinceEpoch(
              ((m['time'] ?? 0) as num).toInt()),
        ));
      }
      final keys = {for (final f in found) '${f.folder}/${f.name}'};
      final keep = [
        for (final i in _items)
          if (!keys.contains('${i.folder}/${i.name}') &&
              File(i.path).existsSync())
            i,
      ];
      final all = [...found, ...keep];
      all.sort((a, b) => b.time.compareTo(a.time));
      if (!mounted) return;
      setState(() {
        _items
          ..clear()
          ..addAll(all);
        _buildPages();
      });
      _Store.save(_items);
    } catch (_) {}
  }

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
            Positioned.fill(child: TpFireGlow(color: _skyColor(DateTime.now()))),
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
          if (i == 2) _scan();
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

/// Border liquid glass: sisi lurus abu terang, dan tiap lengkungan memudar
/// ke hitam tepat di tengah lengkungannya.
class _EdgePainter extends CustomPainter {
  _EdgePainter(this.radius, this.strength);
  final double radius;
  final double strength;

  @override
  void paint(Canvas canvas, Size size) {
    final s = _cl(strength, 0, 1);
    const sw = 1.4;
    const half = sw / 2;
    final w = size.width;
    final h = size.height;
    final r = math.min(radius, math.min(w, h) / 2) - half;
    if (r <= 0) return;

    final light = Color.fromRGBO(255, 255, 255, .34 + .26 * s);
    final dark = Color.fromRGBO(0, 0, 0, .85);

    final line = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = sw
      ..color = light;

    // Sisi lurus: atas, bawah, kiri, kanan.
    canvas.drawLine(Offset(half + r, half), Offset(w - half - r, half), line);
    canvas.drawLine(
        Offset(half + r, h - half), Offset(w - half - r, h - half), line);
    canvas.drawLine(Offset(half, half + r), Offset(half, h - half - r), line);
    canvas.drawLine(
        Offset(w - half, half + r), Offset(w - half, h - half - r), line);

    // Lengkungan: abu terang di ujung -> hitam di tengah -> abu terang.
    void arc(Offset c, double a0, double sweep) {
      final rect = Rect.fromCircle(center: c, radius: r);
      final p = Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = sw
        ..shader = SweepGradient(
          startAngle: 0,
          endAngle: sweep,
          colors: [light, dark, light],
          stops: const [0, .5, 1],
          transform: GradientRotation(a0),
        ).createShader(rect);
      canvas.drawArc(rect, a0, sweep, false, p);
    }

    final pill = h - 2 * (half + r) < 1; // tidak ada sisi lurus kiri/kanan
    if (pill) {
      // Kiri dan kanan = satu setengah lingkaran penuh, hitam di tengahnya.
      arc(Offset(half + r, h / 2), math.pi / 2, math.pi); // kiri
      arc(Offset(w - half - r, h / 2), 1.5 * math.pi, math.pi); // kanan
    } else {
      arc(Offset(half + r, half + r), math.pi, math.pi / 2); // kiri atas
      arc(Offset(w - half - r, half + r), 1.5 * math.pi, math.pi / 2);
      arc(Offset(w - half - r, h - half - r), 0, math.pi / 2); // kanan bawah
      arc(Offset(half + r, h - half - r), math.pi / 2, math.pi / 2);
    }
  }

  @override
  bool shouldRepaint(_EdgePainter old) =>
      old.radius != radius || old.strength != strength;
}

/// Blur latar hanya dipasang bila perlu: BackdropFilter itu mahal di GPU.
Widget _maybeBlur({
  required bool useBlur,
  required Widget child,
  double sigma = 12,
}) =>
    useBlur
        ? BackdropFilter(
            filter: ImageFilter.blur(sigmaX: sigma, sigmaY: sigma),
            child: child,
          )
        : child;

/// Permukaan kaca: blur + gradasi putih + border hitam-putih selang-seling.
class TpGlass extends StatelessWidget {
  const TpGlass({
    super.key,
    required this.child,
    this.radius = 28,
    this.blur = 12,
    this.blurWhenIdle = true,
    this.strength = 0,
    this.glow = 0,
    this.padding = EdgeInsets.zero,
  });
  final Widget child;
  final double radius;
  final double blur;
  final bool blurWhenIdle;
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
        child: _maybeBlur(
          useBlur: blur > 0 && (blurWhenIdle || st > .02 || gl > .02),
          sigma: blur,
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
                      blurWhenIdle: false,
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
                  child: _maybeBlur(
                    useBlur: grab > .03,
                    sigma: 10 * grab + .5,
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
  // Emoji api statis + beberapa percikan kecil di ujungnya (~15 fps).
  final ValueNotifier<double> _t = ValueNotifier<double>(0);
  late final Ticker _ticker;
  int _last = -1000;
  double _offset = 0; // supaya waktu lanjut mulus setelah dijeda

  void _syncPause() {
    if (_glowPaused.value) {
      if (_ticker.isActive) _ticker.stop();
    } else if (!_ticker.isActive) {
      _offset = _t.value;
      _last = -1000;
      _ticker.start();
    }
  }

  @override
  void initState() {
    super.initState();
    _ticker = createTicker((d) {
      final ms = d.inMilliseconds;
      if (ms - _last < 66) return;
      _last = ms;
      _t.value = _offset + ms / 1000.0;
    })
      ..start();
    _glowPaused.addListener(_syncPause);
  }

  @override
  void dispose() {
    _glowPaused.removeListener(_syncPause);
    _ticker.dispose();
    _t.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: widget.size,
      height: widget.size * 1.15,
      child: Stack(
        clipBehavior: Clip.none,
        children: [
          Center(
            child: Text(
              '\u{1F525}',
              style: TextStyle(fontSize: widget.size * .86, height: 1),
            ),
          ),
          Positioned.fill(
            child: RepaintBoundary(
              child: CustomPaint(painter: _SparkPainter(_t)),
            ),
          ),
        ],
      ),
    );
  }
}

class _SparkPainter extends CustomPainter {
  _SparkPainter(this.t) : super(repaint: t);
  final ValueListenable<double> t;
  static const _n = 5;

  @override
  void paint(Canvas canvas, Size s) {
    final time = t.value;
    final cx = s.width / 2;
    final tipY = s.height * .20;
    final p = Paint();
    for (var i = 0; i < _n; i++) {
      final seed = i * .37 + .11;
      final u = (time * .85 + seed * 2.3) % 1.0; // umur percikan 0..1
      final dir = i.isEven ? -1.0 : 1.0;
      final dx = dir *
          (s.width * .06 + s.width * .16 * u) *
          (.6 + .4 * math.sin(seed * 9));
      final x = cx + dx + math.sin(time * 5 + i) * 1.2;
      final y = tipY - u * s.height * .30;
      final a = (1 - u) * (1 - u);
      final r = (1.0 + (i % 3) * .45) * (1 - u * .6);
      p.color = Color.lerp(
        const Color(0xFFFFE08A),
        const Color(0xFFFF7A1A),
        u,
      )!
          .withAlpha((a * 255).round().clamp(0, 255));
      canvas.drawCircle(Offset(x, y), r, p);
    }
  }

  @override
  bool shouldRepaint(_SparkPainter old) => false;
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
// Pustaka: pilih cara memutar (GlassDialog) + pemutar
// ===========================================================================

Future<File> _resolveItemFile(LibItem it) async {
  // Utama: salin lewat content:// (ContentResolver) -> selalu bisa dibaca,
  // tidak bergantung izin path Download (scoped storage Android 11+).
  if (it.uri.startsWith('content://')) {
    try {
      final p = await _native.invokeMethod<String>('cache', {
        'uri': it.uri,
        'name': '${DateTime.now().microsecondsSinceEpoch}-${it.name}',
      });
      if (p != null) {
        final f = File(p);
        if (await f.exists() && await f.length() > 0) return f;
      }
    } catch (_) {}
  }
  if (it.path.isNotEmpty) {
    final f = File(it.path);
    if (await f.exists() && await f.length() > 0) return f;
  }
  throw Exception('File tidak ditemukan atau kosong');
}

// Penjaga: satu jenis dialog hanya boleh terbuka satu kali (anti tab dobel).
bool _sheetOpen = false;
bool _playerOpen = false;
bool _menuOpen = false;
bool _editorOpen = false;
bool _restoreOpen = false;
bool _cardOpen = false;

/// Diisi Shell: dipanggil saat sebuah file baru disimpan (mis. hasil kartu).
void Function(LibItem item)? _savedHook;

/// Diisi Shell: daftar unduhan terkini, dipakai untuk antrean putar otomatis.
List<LibItem> Function()? _queueOf;

Future<void> openItemSheet(BuildContext host, LibItem item) {
  if (_sheetOpen) return Future.value();
  _sheetOpen = true;
  return GlassDialog.show<void>(
    context: host,
    barrierDismissible: true,
    title: item.name,
    message: 'Putar dengan',
    actions: [
      GlassDialogAction(
        label: 'Putar di Toolbox',
        isPrimary: true,
        onPressed: () {
          Navigator.of(host).pop();
          _after(() => _playInApp(host, item));
        },
      ),
      if (item.kind == 'audio')
        GlassDialogAction(
          label: 'Buat kartu',
          onPressed: () {
            Navigator.of(host).pop();
            _after(() {
              if (host.mounted) openCardMaker(host, item);
            });
          },
        ),
      GlassDialogAction(
        label: 'Pilih aplikasi lain',
        onPressed: () {
          Navigator.of(host).pop();
          _openExternal(host, item);
        },
      ),
      GlassDialogAction(
        label: 'Batal',
        onPressed: () => Navigator.of(host).pop(),
      ),
    ],
  ).whenComplete(() => _sheetOpen = false);
}

Future<void> _playInApp(BuildContext host, LibItem item) {
  if (_playerOpen) return Future.value();
  _playerOpen = true;
  final all = _queueOf?.call() ?? <LibItem>[];
  final same = [
    for (final e in all)
      if (e.kind == item.kind) e,
  ];
  var idx = same.indexWhere((e) => e.uri == item.uri);
  final queue = idx >= 0 ? same : <LibItem>[item];
  if (idx < 0) idx = 0;
  return GlassDialog.show<void>(
    context: host,
    title: 'Pemutar',
    content: _MediaPlayer(
      video: item.kind == 'video',
      queue: queue,
      index: idx,
    ),
    actions: [
      GlassDialogAction(
        label: 'Tutup',
        onPressed: () => Navigator.of(host).pop(),
      ),
    ],
  ).whenComplete(() => _playerOpen = false);
}

Future<void> _openExternal(BuildContext host, LibItem item) async {
  try {
    await _native.invokeMethod<bool>('open', {
      'uri': item.uri,
      'mime': item.mime,
    });
  } catch (e) {
    if (!host.mounted) return;
    await GlassDialog.show<void>(
      context: host,
      title: 'Tidak bisa membuka',
      message: '$e',
      actions: [
        GlassDialogAction(
          label: 'Oke',
          onPressed: () => Navigator.of(host).pop(),
        ),
      ],
    );
  }
}

/// Pemutar sederhana (video / audio) untuk isi dialog.
class _MediaPlayer extends StatefulWidget {
  const _MediaPlayer({
    this.source,
    this.queue = const [],
    this.index = 0,
    required this.video,
  });

  /// Dipakai untuk pratinjau (satu file hasil olahan).
  final Future<File> Function(void Function(String) status)? source;

  /// Dipakai untuk memutar unduhan: daftar sejenis, putar otomatis berikutnya.
  final List<LibItem> queue;
  final int index;
  final bool video;

  @override
  State<_MediaPlayer> createState() => _MediaPlayerState();
}

class _MediaPlayerState extends State<_MediaPlayer> {
  // Video: video_player. Audio: audioplayers (MediaPlayer bawaan Android).
  VideoPlayerController? _c;
  ap.AudioPlayer? _a;
  final List<StreamSubscription<dynamic>> _subs = [];
  Duration _aPos = Duration.zero;
  Duration _aDur = Duration.zero;
  bool _aPlaying = false;
  bool _repeat = false;
  bool _done = false;
  int _i = 0;
  int _seq = 0; // hanya permintaan terbaru yang boleh memutar (anti dobel)
  String _msg = 'Menyiapkan...';
  String _err = '';
  bool _ready = false;

  bool get _hasQueue => widget.queue.isNotEmpty;
  String get _title => _hasQueue ? widget.queue[_i].name : '';

  @override
  void initState() {
    super.initState();
    _i = _hasQueue
        ? math.min(math.max(widget.index, 0), widget.queue.length - 1)
        : 0;
    // Mulai setelah frame pertama (tidak memanggil setState di initState).
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _start(_i);
    });
  }

  Future<void> _fgs(bool on) async {
    if (widget.video) return;
    try {
      await _native.invokeMethod('fgs', {
        'on': on,
        'title': _title.isEmpty ? 'Toolbox' : _title,
      });
    } catch (_) {}
  }

  Future<void> _stopCurrent() async {
    for (final s in _subs) {
      await s.cancel();
    }
    _subs.clear();
    final a = _a;
    final c = _c;
    _a = null;
    _c = null;
    if (mounted) setState(() => _ready = false);
    await WidgetsBinding.instance.endOfFrame;
    try {
      await a?.dispose();
    } catch (_) {}
    try {
      await c?.dispose();
    } catch (_) {}
  }

  Future<void> _start(int i) async {
    final seq = ++_seq;
    _done = false;
    if (mounted) {
      setState(() {
        _i = i;
        _err = '';
        _msg = 'Menyiapkan...';
        _aPos = Duration.zero;
        _aDur = Duration.zero;
        _aPlaying = false;
      });
    }
    await _stopCurrent();
    if (!mounted || seq != _seq) return;
    try {
      final File f = _hasQueue
          ? await _resolveItemFile(widget.queue[i])
          : await widget.source!((m) {
              if (mounted && seq == _seq) setState(() => _msg = m);
            });
      if (!mounted || seq != _seq) return;

      if (widget.video) {
        final c = VideoPlayerController.file(f);
        _c = c;
        await c.initialize();
        if (!mounted || seq != _seq) {
          if (_c == c) _c = null;
          await c.dispose();
          return;
        }
        c.addListener(() {
          if (!mounted || _c != c) return;
          final v = c.value;
          if (!_done &&
              v.duration > Duration.zero &&
              v.position >= v.duration &&
              !v.isPlaying) {
            _done = true;
            _onComplete();
          }
          setState(() {});
        });
        await c.play();
        if (mounted && seq == _seq) setState(() => _ready = true);
      } else {
        final a = ap.AudioPlayer();
        _a = a;
        await a.setReleaseMode(ap.ReleaseMode.stop);
        _subs.addAll([
          a.onPositionChanged.listen((d) {
            if (mounted && _a == a) setState(() => _aPos = d);
          }),
          a.onDurationChanged.listen((d) {
            if (mounted && _a == a) setState(() => _aDur = d);
          }),
          a.onPlayerStateChanged.listen((st) {
            if (mounted && _a == a) {
              setState(() => _aPlaying = st == ap.PlayerState.playing);
            }
          }),
          a.onPlayerComplete.listen((_) {
            if (mounted && _a == a) {
              setState(() {
                _aPlaying = false;
                _aPos = Duration.zero;
              });
              _onComplete();
            }
          }),
        ]);
        await a.setSource(ap.DeviceFileSource(f.path));
        await a.resume();
        if (!mounted || seq != _seq) return;
        setState(() => _ready = true);
        _fgs(true); // jaga audio tetap jalan saat aplikasi ditinggalkan
      }
    } catch (e) {
      if (mounted && seq == _seq) setState(() => _err = '$e');
    }
  }

  void _onComplete() {
    if (_repeat) {
      _replay();
      return;
    }
    if (_hasQueue && _i + 1 < widget.queue.length) {
      _start(_i + 1); // putar otomatis item berikutnya
      return;
    }
    _fgs(false);
  }

  Future<void> _replay() async {
    _done = false;
    final a = _a;
    if (a != null) {
      await a.seek(Duration.zero);
      await a.resume();
      return;
    }
    final c = _c;
    if (c != null) {
      await c.seekTo(Duration.zero);
      await c.play();
    }
  }

  @override
  void dispose() {
    _seq++;
    for (final s in _subs) {
      s.cancel();
    }
    final a = _a;
    final c = _c;
    _a = null;
    _c = null;
    a?.dispose();
    c?.dispose();
    _fgs(false);
    super.dispose();
  }

  Future<void> _toggle() async {
    if (!_ready) return;
    final a = _a;
    if (a != null) {
      if (_aPlaying) {
        await a.pause();
      } else {
        if (_aDur > Duration.zero && _aPos >= _aDur) {
          await a.seek(Duration.zero);
        }
        await a.resume();
      }
      return;
    }
    final c = _c;
    if (c == null) return;
    if (c.value.isPlaying) {
      await c.pause();
    } else {
      if (c.value.position >= c.value.duration) await c.seekTo(Duration.zero);
      _done = false;
      await c.play();
    }
  }

  void _seek(double ms) {
    final d = Duration(milliseconds: ms.round());
    if (_a != null) {
      _a!.seek(d);
    } else {
      _c?.seekTo(d);
    }
  }

  @override
  Widget build(BuildContext context) {
    final v = _c?.value;
    final isAudio = _a != null;
    final dur = (isAudio
            ? _aDur.inMilliseconds
            : (v?.duration.inMilliseconds ?? 0))
        .toDouble();
    final pos = _cl(
      (isAudio ? _aPos.inMilliseconds : (v?.position.inMilliseconds ?? 0))
          .toDouble(),
      0,
      dur,
    );
    final playing = isAudio ? _aPlaying : (v?.isPlaying ?? false);
    var ratio = v?.aspectRatio ?? .56;
    if (ratio <= 0) ratio = .56;
    final multi = widget.queue.length > 1;

    return Padding(
      padding: const EdgeInsets.only(top: 8),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (_hasQueue)
            Padding(
              padding: const EdgeInsets.only(bottom: 8, left: 4, right: 4),
              child: Text(
                _title,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                textAlign: TextAlign.center,
                style: const TextStyle(
                  fontSize: 14,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
          if (widget.video && _ready && _c != null)
            Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxHeight: 300),
                child: AspectRatio(
                  aspectRatio: ratio,
                  child: ClipRRect(
                    borderRadius: BorderRadius.circular(16),
                    child: GestureDetector(
                      onTap: _toggle,
                      child: VideoPlayer(_c!),
                    ),
                  ),
                ),
              ),
            )
          else
            Container(
              height: 110,
              decoration: BoxDecoration(
                color: _w(.07),
                borderRadius: BorderRadius.circular(16),
              ),
              alignment: Alignment.center,
              padding: const EdgeInsets.symmetric(horizontal: 12),
              child: _err.isNotEmpty
                  ? Text(_err,
                      textAlign: TextAlign.center,
                      style: const TextStyle(color: _muted, fontSize: 13))
                  : (_ready
                      ? Icon(
                          widget.video
                              ? Icons.movie_rounded
                              : Icons.music_note_rounded,
                          size: 48)
                      : Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            const SizedBox(
                              width: 22,
                              height: 22,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            ),
                            const SizedBox(height: 10),
                            Text(_msg,
                                textAlign: TextAlign.center,
                                style: const TextStyle(
                                    color: _muted, fontSize: 13)),
                          ],
                        )),
            ),
          const SizedBox(height: 10),
          CupertinoSlider(
            value: pos,
            min: 0,
            max: dur <= 0 ? 1 : dur,
            activeColor: Colors.white,
            onChanged: dur <= 0 ? null : _seek,
          ),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 6),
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
          Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              if (multi)
                IconButton(
                  iconSize: 34,
                  onPressed: () => _i > 0 ? _start(_i - 1) : _replay(),
                  icon: const Icon(Icons.skip_previous_rounded),
                ),
              IconButton(
                iconSize: 46,
                onPressed: _ready ? _toggle : null,
                icon: Icon(playing
                    ? Icons.pause_circle_filled_rounded
                    : Icons.play_circle_fill_rounded),
              ),
              if (multi)
                IconButton(
                  iconSize: 34,
                  onPressed:
                      _i + 1 < widget.queue.length ? () => _start(_i + 1) : null,
                  icon: const Icon(Icons.skip_next_rounded),
                ),
              IconButton(
                iconSize: 26,
                tooltip: 'Ulangi',
                onPressed: () => setState(() => _repeat = !_repeat),
                icon: Icon(
                  Icons.repeat_rounded,
                  color: _repeat ? Colors.white : _muted,
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

// ===========================================================================
// Tekan lama pada unduhan: menu kaca -> edit (warna video, suara, tempo)
// ===========================================================================

void _after(VoidCallback fn) {
  Future.delayed(const Duration(milliseconds: 260), fn);
}

/// Tekan lama pada item unduhan: tampilan kartu TIDAK berubah, hanya muncul
/// dialog pilihan (Putar, Edit, Kembalikan ke asli, Buka di aplikasi lain).
Widget tpItemMenu({
  required LibItem item,
  required double radius,
  required void Function(LibItem item) onOpen,
  required void Function(LibItem item) onEdit,
  required void Function(LibItem item) onRestore,
  required Widget child,
}) {
  return Builder(
    builder: (ctx) => GestureDetector(
      onLongPressStart: (d) {
        HapticFeedback.mediumImpact();
        final box = ctx.findRenderObject() as RenderBox?;
        final rect = (box != null && box.hasSize)
            ? box.localToGlobal(Offset.zero) & box.size
            : Rect.fromCenter(
                center: d.globalPosition, width: 1, height: 1);
        _showItemMenu(ctx, item,
            anchor: rect,
            touch: d.globalPosition,
            onEdit: onEdit,
            onRestore: onRestore);
      },
      child: child,
    ),
  );
}

/// Dipakai TpFireGlow: true = animasi latar dijeda (saat menu terbuka).
final ValueNotifier<bool> _glowPaused = ValueNotifier<bool>(false);

class _MenuAct {
  const _MenuAct(this.label, this.icon, this.onTap);
  final String label;
  final IconData icon;
  final VoidCallback onTap;
}

/// Menentukan posisi menu: di bawah item bila muat, kalau tidak di atas,
/// kalau keduanya tidak muat -> di samping dan memanjang ke atas/bawah.
class _MenuLayout extends SingleChildLayoutDelegate {
  _MenuLayout({
    required this.anchor,
    required this.touch,
    required this.safe,
  });
  final Rect anchor;
  final Offset touch;
  final EdgeInsets safe;

  static const double gap = 8;
  static const double edge = 10;

  @override
  BoxConstraints getConstraintsForChild(BoxConstraints c) {
    final maxH = c.maxHeight - safe.top - safe.bottom - edge * 2;
    return BoxConstraints(
      minWidth: 0,
      maxWidth: math.min(270, c.maxWidth - edge * 2),
      minHeight: 0,
      maxHeight: maxH,
    );
  }

  @override
  Offset getPositionForChild(Size size, Size child) {
    final top = safe.top + edge;
    final bottom = size.height - safe.bottom - edge;
    final spaceBelow = bottom - (anchor.bottom + gap);
    final spaceAbove = (anchor.top - gap) - top;

    double clampX(double x) =>
        x.clamp(edge, math.max(edge, size.width - child.width - edge)).toDouble();
    double clampY(double y) =>
        y.clamp(top, math.max(top, bottom - child.height)).toDouble();

    // 1) muat di bawah item
    if (child.height <= spaceBelow) {
      return Offset(clampX(touch.dx - 24), anchor.bottom + gap);
    }
    // 2) muat di atas item
    if (child.height <= spaceAbove) {
      return Offset(clampX(touch.dx - 24), anchor.top - gap - child.height);
    }
    // 3) tidak muat: di samping item, memanjang ke atas (kalau item di
    //    bagian bawah layar) atau ke bawah (kalau di bagian atas).
    final rightRoom = size.width - edge - (anchor.right + gap);
    final leftRoom = (anchor.left - gap) - edge;
    double x;
    if (rightRoom >= child.width) {
      x = anchor.right + gap;
    } else if (leftRoom >= child.width) {
      x = anchor.left - gap - child.width;
    } else {
      // item selebar layar: nempel ke sisi tempat jari menekan
      x = touch.dx > size.width / 2
          ? size.width - child.width - edge
          : edge;
    }
    final lowerHalf = anchor.center.dy > size.height / 2;
    final y = lowerHalf
        ? bottom - child.height // naik dari bawah
        : top; // turun dari atas
    return Offset(clampX(x), clampY(math.min(y, anchor.bottom)));
  }

  @override
  bool shouldRelayout(_MenuLayout old) =>
      old.anchor != anchor || old.touch != touch || old.safe != safe;
}

Future<void> _showItemMenu(
  BuildContext host,
  LibItem item, {
  required Rect anchor,
  required Offset touch,
  required void Function(LibItem item) onEdit,
  required void Function(LibItem item) onRestore,
}) {
  if (_menuOpen) return Future.value();
  _menuOpen = true;
  _glowPaused.value = true; // hentikan animasi latar selama menu terbuka

  final media = item.kind != 'image';
  final nav = Navigator.of(host, rootNavigator: true);

  void run(VoidCallback fn) {
    nav.pop();
    _after(fn);
  }

  final acts = <_MenuAct>[
    if (media)
      _MenuAct('Putar', Icons.play_circle_outline_rounded, () {
        run(() {
          if (host.mounted) _playInApp(host, item);
        });
      }),
    if (media)
      _MenuAct('Edit', Icons.tune_rounded, () => run(() => onEdit(item))),
    if (item.kind == 'audio')
      _MenuAct('Buat kartu', Icons.image_outlined, () {
        run(() {
          if (host.mounted) openCardMaker(host, item);
        });
      }),
    if (media && _Bk.has(item.uri))
      _MenuAct('Kembalikan ke asli', Icons.restore_rounded,
          () => run(() => onRestore(item))),
    _MenuAct('Buka di aplikasi lain', Icons.open_in_new_rounded, () {
      run(() {
        if (host.mounted) _openExternal(host, item);
      });
    }),
  ];

  final mq = MediaQuery.of(host);
  final size = mq.size;
  // Titik asal animasi membesar: sisi tempat jari menekan.
  final ox = touch.dx > size.width / 2 ? 1.0 : -1.0;
  final oy = anchor.center.dy > size.height / 2 ? 1.0 : -1.0;

  return showGeneralDialog<void>(
    context: host,
    useRootNavigator: true,
    barrierDismissible: true,
    barrierLabel: 'Tutup menu',
    // Scrim polos: murah. TIDAK ada BackdropFilter / shader kaca di sini.
    barrierColor: const Color(0x66000000),
    transitionDuration: const Duration(milliseconds: 170),
    pageBuilder: (ctx, a, b) => const SizedBox.shrink(),
    transitionBuilder: (ctx, anim, _, __) {
      final curved = CurvedAnimation(
        parent: anim,
        curve: Curves.easeOutCubic,
        reverseCurve: Curves.easeInCubic,
      );
      return CustomSingleChildLayout(
        delegate: _MenuLayout(anchor: anchor, touch: touch, safe: mq.padding),
        child: FadeTransition(
          opacity: curved,
          child: ScaleTransition(
            scale: Tween<double>(begin: .88, end: 1).animate(curved),
            alignment: Alignment(ox, oy),
            child: RepaintBoundary(
              child: _ItemMenuCard(item: item, acts: acts),
            ),
          ),
        ),
      );
    },
  ).whenComplete(() {
    _menuOpen = false;
    _glowPaused.value = false;
  });
}

class _ItemMenuCard extends StatelessWidget {
  const _ItemMenuCard({required this.item, required this.acts});
  final LibItem item;
  final List<_MenuAct> acts;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: const Color(0xFA16171C), // hampir solid, tanpa blur
      elevation: 0,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(26),
        side: BorderSide(color: _w(.09)),
      ),
      clipBehavior: Clip.antiAlias,
      child: IntrinsicWidth(
        child: SingleChildScrollView(
          physics: const ClampingScrollPhysics(),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 14, 16, 12),
                child: Row(
                  children: [
                    Container(
                      width: 44,
                      height: 44,
                      decoration: BoxDecoration(
                        color: _w(.10),
                        borderRadius: BorderRadius.circular(12),
                      ),
                      child: Icon(_kindIcon(item.kind), size: 24),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            item.name,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                              fontSize: 16,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                          Text(
                            'Download/${item.folder}',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style:
                                const TextStyle(color: _muted, fontSize: 13),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
              Container(height: 6, color: const Color(0x66000000)),
              for (var i = 0; i < acts.length; i++) ...[
                InkWell(
                  onTap: acts[i].onTap,
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                        horizontal: 18, vertical: 15),
                    child: Row(
                      children: [
                        Expanded(
                          child: Text(
                            acts[i].label,
                            style: const TextStyle(fontSize: 17),
                          ),
                        ),
                        const SizedBox(width: 16),
                        Icon(acts[i].icon, size: 22),
                      ],
                    ),
                  ),
                ),
                if (i != acts.length - 1)
                  Container(height: 1, color: _w(.06)),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

Future<void> _runFfmpeg(List<String> args) async {
  final session = await FFmpegKit.executeWithArguments(args);
  final rc = await session.getReturnCode();
  if (rc == null || rc.getValue() != 0) {
    final out = (await session.getOutput()) ?? '';
    final tail = out.length > 240 ? out.substring(out.length - 240) : out;
    throw Exception('FFmpeg gagal: $tail');
  }
}

/// Mengolah file unduhan dengan EditSpec. preview = 12 detik pertama, kecil.
Future<void> _ffEdit(
  LibItem item,
  EditSpec e,
  String out, {
  required bool preview,
}) async {
  final src = await _resolveItemFile(item);
  final af = e.audioFilter();
  final look = e.lookFilter();
  final speed = e.speed;
  final lim = preview ? <String>['-t', '12'] : <String>[];

  if (item.kind == 'audio') {
    await _runFfmpeg([
      '-y',
      '-i',
      src.path,
      '-vn',
      if (af != null) ...['-af', af],
      '-c:a',
      'aac',
      '-b:a',
      '192k',
      ...lim,
      out,
    ]);
    return;
  }

  final vf = <String>[
    if (look != null) look,
    if ((speed - 1).abs() > .0005) 'setpts=PTS/${speed.toStringAsFixed(4)}',
    if (preview) 'scale=-2:480',
  ];
  final vArgs = vf.isNotEmpty
      ? [
          '-c:v',
          'libx264',
          '-preset',
          'ultrafast',
          '-crf',
          preview ? '30' : '24',
          '-pix_fmt',
          'yuv420p',
        ]
      : ['-c:v', 'copy'];
  final aArgs = af != null
      ? ['-af', af, '-c:a', 'aac', '-b:a', '192k']
      : ['-c:a', 'copy'];
  await _runFfmpeg([
    '-y',
    '-i',
    src.path,
    if (vf.isNotEmpty) ...['-vf', vf.join(',')],
    ...vArgs,
    ...aArgs,
    ...lim,
    out,
  ]);
}

/// Cadangan file asli, disimpan di penyimpanan privat aplikasi (bukan galeri).
/// Satu cadangan per file; dihapus saat "Kembalikan ke asli".
class _Bk {
  static final Map<String, Map<String, String>> _m = {};
  static bool has(String uri) => _m.containsKey(uri);
  static Map<String, String>? of(String uri) => _m[uri];

  static Future<File> _file() async => File(
      '${(await getApplicationSupportDirectory()).path}/originals.json');

  static Future<Directory> dir() async {
    final d = Directory(
        '${(await getApplicationSupportDirectory()).path}/originals');
    if (!await d.exists()) await d.create(recursive: true);
    return d;
  }

  static Future<void> load() async {
    try {
      final f = await _file();
      if (!await f.exists()) return;
      final j = jsonDecode(await f.readAsString()) as Map<String, dynamic>;
      _m
        ..clear()
        ..addAll({
          for (final e in j.entries)
            e.key: Map<String, String>.from(e.value as Map),
        });
    } catch (_) {}
  }

  static Future<void> _save() async {
    try {
      await (await _file()).writeAsString(jsonEncode(_m));
    } catch (_) {}
  }

  static Future<void> put(String uri, Map<String, String> v) async {
    _m[uri] = v;
    await _save();
  }

  static Future<void> rekey(String from, String to) async {
    if (from == to) return;
    final v = _m.remove(from);
    if (v != null) {
      _m[to] = v;
      await _save();
    }
  }

  static Future<void> drop(String uri) async {
    final v = _m.remove(uri);
    if (v != null) {
      try {
        await File(v['file']!).delete();
      } catch (_) {}
      await _save();
    }
  }
}

/// Mengganti isi [old] dengan file [src].
/// Nama sama -> menimpa file yang sama (tanpa duplikat).
/// Nama beda (mis. .mp3 -> .m4a) -> simpan baru lalu hapus yang lama.
Future<LibItem> _replaceItem(
  LibItem old,
  String src,
  String newName,
  String mime,
) async {
  final sub = old.folder.isEmpty ? 'Toolpack/Edit' : old.folder;
  final same = newName.toLowerCase() == old.name.toLowerCase();
  if (same && old.uri.isNotEmpty) {
    try {
      await _native.invokeMethod('overwrite', {'uri': old.uri, 'path': src});
      return LibItem(
        name: old.name,
        path: old.path,
        uri: old.uri,
        kind: old.kind,
        folder: old.folder,
      );
    } catch (_) {
      // Tidak boleh menimpa (bukan dibuat aplikasi ini): simpan sebagai baru.
    }
  }
  final r = await _native.invokeMapMethod<String, String>('save', {
    'path': src,
    'sub': sub,
    'name': newName,
    'mime': mime,
  });
  final neu = LibItem(
    name: r?['name'] ?? newName,
    path: r?['path'] ?? '',
    uri: r?['uri'] ?? '',
    kind: old.kind,
    folder: sub,
  );
  if (neu.uri != old.uri && old.uri.isNotEmpty) {
    try {
      await _native.invokeMethod('delete', {'uri': old.uri});
    } catch (_) {}
  }
  return neu;
}

Future<void> _notice(BuildContext host, String title, String msg) {
  return GlassDialog.show<void>(
    context: host,
    title: title,
    message: msg,
    actions: [
      GlassDialogAction(
        label: 'OK',
        isPrimary: true,
        onPressed: () => Navigator.of(host).pop(),
      ),
    ],
  );
}

/// Kembalikan file ke versi asli dari cadangan.
Future<void> restoreOriginal(
  BuildContext host,
  LibItem item, {
  required void Function(LibItem old, LibItem neu) onDone,
}) {
  final rec = _Bk.of(item.uri);
  if (rec == null || _restoreOpen) return Future.value();
  _restoreOpen = true;

  Future<void> run() async {
    try {
      final bf = File(rec['file']!);
      if (!await bf.exists()) {
        await _Bk.drop(item.uri);
        if (host.mounted) {
          await _notice(host, 'Cadangan hilang',
              'File asli tidak ditemukan lagi, jadi tidak bisa dikembalikan.');
        }
        return;
      }
      final neu = await _replaceItem(
        item,
        bf.path,
        rec['name'] ?? item.name,
        rec['mime'] ?? item.mime,
      );
      await _Bk.drop(item.uri);
      onDone(item, neu);
    } catch (e) {
      if (host.mounted) await _notice(host, 'Gagal mengembalikan', '$e');
    }
  }

  return GlassDialog.show<void>(
    context: host,
    title: 'Kembalikan ke asli?',
    message: 'Hasil edit akan diganti dengan file aslinya.',
    actions: [
      GlassDialogAction(
        label: 'Kembalikan',
        isPrimary: true,
        onPressed: () {
          Navigator.of(host).pop();
          run();
        },
      ),
      GlassDialogAction(
        label: 'Batal',
        onPressed: () => Navigator.of(host).pop(),
      ),
    ],
  ).whenComplete(() => _restoreOpen = false);
}

/// Editor unduhan. Hasil edit MENIMPA file aslinya (tidak ada duplikat).
/// File asli disimpan satu kali sebagai cadangan privat, supaya tombol
/// "Kembalikan ke asli" di menu tekan-lama bisa memulihkannya.
Future<void> openEditor(
  BuildContext host,
  LibItem item, {
  required void Function(LibItem old, LibItem neu) onDone,
}) {
  if (_editorOpen) return Future.value();
  _editorOpen = true;
  final spec = EditSpec();
  final status = ValueNotifier<String>('');
  final isVideo = item.kind == 'video';
  var busy = false;

  Future<void> preview() async {
    if (busy) return;
    if (!spec.changed) {
      status.value = 'Pilih warna atau suara dulu, baru pratinjau.';
      return;
    }
    status.value = '';
    await GlassDialog.show<void>(
      context: host,
      title: 'Pratinjau',
      content: _MediaPlayer(
        video: isVideo,
        source: (st) async {
          st('Memproses (FFmpeg)...');
          final tmp = await getTemporaryDirectory();
          final out = '${tmp.path}/preview-'
              '${DateTime.now().millisecondsSinceEpoch}.${isVideo ? 'mp4' : 'm4a'}';
          await _ffEdit(item, spec, out, preview: true);
          return File(out);
        },
      ),
      actions: [
        GlassDialogAction(
          label: 'Tutup',
          onPressed: () => Navigator.of(host).pop(),
        ),
      ],
    );
  }

  Future<void> save() async {
    if (busy) return;
    if (!spec.changed) {
      status.value = 'Belum ada perubahan. Pilih warna atau suara dulu.';
      return;
    }
    busy = true;
    status.value = 'Memproses (FFmpeg)...';
    File? backup;
    try {
      final tmp = await getTemporaryDirectory();
      final ext = isVideo ? 'mp4' : 'm4a';
      final dot = item.name.lastIndexOf('.');
      final base = dot > 0 ? item.name.substring(0, dot) : item.name;
      final newName = '$base.$ext';
      final out = '${tmp.path}/edit-${DateTime.now().millisecondsSinceEpoch}.$ext';

      await _ffEdit(item, spec, out, preview: false);
      final outFile = File(out);
      if (!await outFile.exists() || await outFile.length() == 0) {
        throw Exception('Hasil edit kosong (FFmpeg tidak menghasilkan file)');
      }

      // Cadangan file asli: hanya sekali (edit berikutnya memakai yang sama).
      final hadBackup = _Bk.has(item.uri);
      Map<String, String>? rec;
      if (!hadBackup) {
        status.value = 'Menyimpan cadangan asli...';
        final src = await _resolveItemFile(item);
        final dir = await _Bk.dir();
        backup = await src.copy(
            '${dir.path}/${DateTime.now().millisecondsSinceEpoch}-${item.name}');
        rec = {
          'file': backup.path,
          'name': item.name,
          'mime': item.mime,
        };
      }

      status.value = 'Menimpa file...';
      final neu = await _replaceItem(
        item,
        out,
        newName,
        isVideo ? 'video/mp4' : 'audio/mp4',
      );
      if (hadBackup) {
        await _Bk.rekey(item.uri, neu.uri);
      } else {
        await _Bk.put(neu.uri, rec!);
      }
      try {
        await outFile.delete();
      } catch (_) {}
      onDone(item, neu);
      if (host.mounted) Navigator.of(host).pop();
    } catch (e) {
      try {
        await backup?.delete();
      } catch (_) {}
      status.value = 'Gagal: $e';
    } finally {
      busy = false;
    }
  }

  return GlassDialog.show<void>(
    context: host,
    title: 'Edit',
    message: item.name,
    content: _EditorBody(
      edit: spec,
      video: isVideo,
      status: status,
      onPreview: preview,
    ),
    actions: [
      GlassDialogAction(label: 'Simpan', isPrimary: true, onPressed: save),
      GlassDialogAction(
        label: 'Batal',
        onPressed: () {
          if (!busy) Navigator.of(host).pop();
        },
      ),
    ],
  ).whenComplete(() => _editorOpen = false);
}

class _EditorBody extends StatelessWidget {
  const _EditorBody({
    required this.edit,
    required this.video,
    required this.status,
    required this.onPreview,
  });
  final EditSpec edit;
  final bool video;
  final ValueNotifier<String> status;
  final VoidCallback onPreview;

  Widget _label(String t) => Padding(
        padding: const EdgeInsets.fromLTRB(2, 14, 0, 6),
        child: Text(
          t.toUpperCase(),
          style: const TextStyle(
            color: _muted,
            fontSize: 12,
            fontWeight: FontWeight.w700,
            letterSpacing: 1.1,
          ),
        ),
      );

  Widget _pill(String label, IconData icon, VoidCallback onTap) => Expanded(
        child: TpPressable(
          onTap: onTap,
          child: Container(
            height: 44,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: _w(.10),
              borderRadius: BorderRadius.circular(22),
              border: Border.all(color: _w(.16)),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(icon, size: 18),
                const SizedBox(width: 6),
                Text(label,
                    style: const TextStyle(fontWeight: FontWeight.w600)),
              ],
            ),
          ),
        ),
      );

  @override
  Widget build(BuildContext context) {
    return ConstrainedBox(
      constraints: BoxConstraints(
        maxHeight: MediaQuery.of(context).size.height * .52,
      ),
      child: SingleChildScrollView(
        child: AnimatedBuilder(
          animation: edit,
          builder: (context, _) => Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (video) ...[
                _label('Warna video'),
                _PickRows(
                  names: [for (final o in _looks) o.name],
                  descs: [for (final o in _looks) o.desc],
                  selected: edit.look,
                  onPick: (i) => edit.update(look: i),
                ),
              ],
              _label('Gaya suara'),
              _PickRows(
                names: [for (final o in _styles) o.name],
                descs: [for (final o in _styles) o.desc],
                selected: edit.style,
                onPick: (i) => edit.update(style: i),
              ),
              _label('Tempo, nada, volume, bass'),
              _TempoBody(edit: edit),
              const SizedBox(height: 14),
              Row(
                children: [
                  _pill('Pratinjau', Icons.play_arrow_rounded, onPreview),
                  const SizedBox(width: 10),
                  _pill('Normal', Icons.restart_alt_rounded, edit.resetAll),
                ],
              ),
              ValueListenableBuilder<String>(
                valueListenable: status,
                builder: (context, v, _) => v.isEmpty
                    ? const SizedBox(height: 4)
                    : Padding(
                        padding: const EdgeInsets.only(top: 10, left: 2),
                        child: Text(v,
                            style:
                                const TextStyle(color: _muted, fontSize: 13)),
                      ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

// ===========================================================================
// Kartu musik ala iPhone (khusus audio)
// Gambar 1:1 + nama musik + penulis + watermark -> video 720x1280.
// Latar = gambar di-zoom & di-blur. Judul panjang bergerak (marquee), bar
// equalizer dihitung dari lagunya, progress & waktu berjalan.
// ===========================================================================

const int _cW = 720, _cH = 1280, _cFps = 24;
// Kanvas dibuat lebih besar 8 px di tiap sisi (overscan). Video akhir dipotong
// (crop) dari kanvas ini; saat bergoyang, jendela potong yang digeser.
const int _ov = 8, _baseW = 736, _baseH = 1296;
// Kartu: lebih kecil & jauh dari tepi layar (lebar ~76%).
const double _cardX = 86, _cardY = 118, _cardW = 548, _cardH = 981;
const double _padIn = 41;
const double _inX = _cardX + _padIn; // tepi kiri isi kartu
const double _inW = _cardW - 2 * _padIn; // lebar isi kartu (= sampul 1:1)
const double _coverX = _inX, _coverY = _cardY + _padIn, _coverS = _inW;
// Bar beat: kecil, rata kanan.
const int _eqW = 44, _eqH = 36;
const double _eqX = _inX + _inW - _eqW;
// Judul: jauh dari sampul, berhenti sebelum bar beat.
const double _titleCy = 688;
const double _titleH = 44;
const double _titleX = _inX;
const double _titleY = _titleCy - _titleH / 2;
const double _titleW = 384;
const double _eqY = _titleCy + 15 - _eqH / 2;
const double _artistCy = 719;
const double _progX = _inX, _progW = _inW, _progH = 9, _progY = 770;
const double _timeY = 796;
const double _ctrlY = 871;
const double _volY = 971;
const double _pillY = 1036;
const double _marqueeSpeed = 42; // piksel per detik
const double _marqueeHold = 1.2; // judul diam dulu sebelum bergerak

String _cardWmMemo = '';

Future<Uint8List> _pngOf(int w, int h, void Function(Canvas c) draw) async {
  final rec = ui.PictureRecorder();
  final canvas = Canvas(rec, Rect.fromLTWH(0, 0, w.toDouble(), h.toDouble()));
  draw(canvas);
  final img = await rec.endRecording().toImage(w, h);
  final data = await img.toByteData(format: ui.ImageByteFormat.png);
  img.dispose();
  return data!.buffer.asUint8List();
}

TextPainter _tpOne(
  String text,
  double size,
  FontWeight weight,
  Color color, {
  double? maxWidth,
}) {
  final tp = TextPainter(
    text: TextSpan(
      text: text,
      style: TextStyle(
        fontSize: size,
        fontWeight: weight,
        color: color,
        height: 1.1,
      ),
    ),
    textDirection: TextDirection.ltr,
    maxLines: 1,
    ellipsis: maxWidth == null ? null : '\u2026',
  );
  tp.layout(maxWidth: maxWidth ?? double.infinity);
  return tp;
}

String _mmss(int s) => '${s ~/ 60}:${(s % 60).toString().padLeft(2, '0')}';

/// Memotong gambar 1:1 persis seperti yang terlihat di kotak pengatur.
Future<ui.Image> _cropSquare(
  ui.Image img,
  Matrix4 m,
  double viewS,
  double k,
  int out,
) async {
  // Matriks InteractiveViewer = skala + geser. Titik layar -> titik gambar:
  // (titik - geser) / skala, lalu bagi k untuk jadi piksel gambar asli.
  final sc = m.getMaxScaleOnAxis();
  final tr = m.getTranslation();
  final ax = (0 - tr.x) / sc;
  final ay = (0 - tr.y) / sc;
  final bx = (viewS - tr.x) / sc;
  final iw = img.width.toDouble();
  final ih = img.height.toDouble();
  final sz = math.min((bx - ax) / k, math.min(iw, ih));
  final l = (ax / k).clamp(0.0, iw - sz).toDouble();
  final t = (ay / k).clamp(0.0, ih - sz).toDouble();
  final rec = ui.PictureRecorder();
  final canvas = Canvas(rec);
  canvas.drawImageRect(
    img,
    Rect.fromLTWH(l, t, sz, sz),
    Rect.fromLTWH(0, 0, out.toDouble(), out.toDouble()),
    Paint()..filterQuality = FilterQuality.high,
  );
  return rec.endRecording().toImage(out, out);
}

void _drawSpeaker(Canvas c, Offset o, Color color, {bool waves = false}) {
  c.save();
  c.translate(o.dx, o.dy);
  c.scale(.72);
  final p = Path()
    ..moveTo(0, -6)
    ..lineTo(8, -6)
    ..lineTo(17, -14)
    ..lineTo(17, 14)
    ..lineTo(8, 6)
    ..lineTo(0, 6)
    ..close();
  c.drawPath(p, Paint()..color = color);
  if (waves) {
    final st = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 3
      ..strokeCap = StrokeCap.round
      ..color = color;
    for (final r in [9.0, 16.0]) {
      c.drawArc(
        Rect.fromCircle(center: const Offset(17, 0), radius: r),
        -0.85,
        1.7,
        false,
        st,
      );
    }
  }
  c.restore();
}

/// Ikon AirPlay ala iPhone: dua cincin terbuka di bawah + segitiga di tengah-bawah.
void _drawAirplay(Canvas c, Offset o) {
  final ring = Paint()
    ..style = PaintingStyle.stroke
    ..strokeWidth = 2.6
    ..strokeCap = StrokeCap.round
    ..color = Colors.white;
  final cc = Offset(o.dx, o.dy - 2);
  for (final r in [13.5, 8.2]) {
    c.drawArc(Rect.fromCircle(center: cc, radius: r), 2.18, 5.06, false, ring);
  }
  final tri = Path()
    ..moveTo(o.dx - 8.5, o.dy + 12.5)
    ..lineTo(o.dx + 8.5, o.dy + 12.5)
    ..lineTo(o.dx, o.dy + 2.5)
    ..close();
  c.drawPath(tri, Paint()..color = Colors.white);
  c.drawPath(
    tri,
    Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.8
      ..strokeJoin = StrokeJoin.round
      ..color = Colors.white,
  );
}

void _drawArrows(Canvas c, double cx, double cy, bool left) {
  const s = 16.0;
  const w = 29.0;
  final p = Path();
  if (left) {
    p
      ..moveTo(cx - w, cy)
      ..lineTo(cx, cy - s)
      ..lineTo(cx, cy + s)
      ..close()
      ..moveTo(cx, cy)
      ..lineTo(cx + w, cy - s)
      ..lineTo(cx + w, cy + s)
      ..close();
  } else {
    p
      ..moveTo(cx + w, cy)
      ..lineTo(cx, cy - s)
      ..lineTo(cx, cy + s)
      ..close()
      ..moveTo(cx, cy)
      ..lineTo(cx - w, cy - s)
      ..lineTo(cx - w, cy + s)
      ..close();
  }
  c.drawPath(p, Paint()..color = Colors.white);
  c.drawPath(
    p,
    Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 5
      ..strokeJoin = StrokeJoin.round
      ..color = Colors.white,
  );
}

/// Gambar dasar 736x1296: latar (gambar di-zoom + blur) + kartu kaca + semua
/// bagian yang diam. Hanya bagian dinamis yang ditempel FFmpeg di atasnya.
Future<ui.Image> _renderBaseImage(
  ui.Image cover,
  String artist,
  String wm,
  TextPainter? staticTitle,
) {
  final rec = ui.PictureRecorder();
  final c = Canvas(
    rec,
    Rect.fromLTWH(0, 0, _baseW.toDouble(), _baseH.toDouble()),
  );
    final frame = Rect.fromLTWH(0, 0, _baseW.toDouble(), _baseH.toDouble());
    final side = cover.width.toDouble();
    final full = Rect.fromLTWH(0, 0, side, side);

    // 1) latar: gambar yang sama, diperbesar memenuhi layar, lalu di-blur
    final k = (_baseH / side) * 1.25;
    c.saveLayer(
      frame,
      Paint()
        ..imageFilter = ui.ImageFilter.blur(
          sigmaX: 50,
          sigmaY: 50,
          tileMode: TileMode.mirror,
        ),
    );
    c.drawImageRect(
      cover,
      full,
      Rect.fromCenter(center: frame.center, width: side * k, height: side * k),
      Paint()..filterQuality = FilterQuality.medium,
    );
    c.restore();
    c.drawRect(frame, Paint()..color = const Color(0x40000000));

    // semua bagian kartu digeser 8 px (overscan)
    c.translate(_ov.toDouble(), _ov.toDouble());
    // 2) kartu kaca gelap
    final card = RRect.fromRectAndRadius(
      Rect.fromLTWH(_cardX, _cardY, _cardW, _cardH),
      const Radius.circular(46),
    );
    c.drawRRect(card, Paint()..color = const Color(0xB0121212));
    c.save();
    c.clipRRect(card);
    c.drawRect(
      card.outerRect,
      Paint()
        ..shader = ui.Gradient.linear(
          const Offset(0, _cardY),
          const Offset(0, _cardY + 230),
          const [Color(0x24FFFFFF), Color(0x00FFFFFF)],
        ),
    );
    c.restore();
    c.drawRRect(
      card,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.5
        ..color = const Color(0x26FFFFFF),
    );

    // 3) sampul 1:1
    final cr = RRect.fromRectAndRadius(
      Rect.fromLTWH(_coverX, _coverY, _coverS, _coverS),
      const Radius.circular(24),
    );
    c.drawRRect(
      cr.shift(const Offset(0, 10)),
      Paint()
        ..color = const Color(0x59000000)
        ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 18),
    );
    c.save();
    c.clipRRect(cr);
    c.drawImageRect(
      cover,
      full,
      cr.outerRect,
      Paint()..filterQuality = FilterQuality.high,
    );
    c.restore();

    // 4) penulis
    if (artist.isNotEmpty) {
      final tp = _tpOne(artist, 27, FontWeight.w500, const Color(0x99FFFFFF),
          maxWidth: _inW - _eqW - 30);
      tp.paint(c, Offset(_coverX, _artistCy - tp.height / 2));
    }

    // judul yang muat dalam jendela digambar langsung (tidak bergerak)
    if (staticTitle != null) {
      staticTitle.paint(
        c,
        Offset(_titleX, _titleY + (_titleH - staticTitle.height) / 2),
      );
    }

    // 5) trek progress (isinya jalan lewat FFmpeg)
    c.drawRRect(
      RRect.fromRectAndRadius(
        Rect.fromLTWH(_progX, _progY, _progW, _progH),
        const Radius.circular(4.5),
      ),
      Paint()..color = const Color(0x40FFFFFF),
    );

    // 6) tombol: mundur, jeda, maju (kecil, jarak lega)
    _drawArrows(c, 360 - 148, _ctrlY, true);
    _drawArrows(c, 360 + 148, _ctrlY, false);
    for (final dx in [-13.5, 13.5]) {
      c.drawRRect(
        RRect.fromRectAndRadius(
          Rect.fromCenter(
              center: Offset(360 + dx, _ctrlY), width: 17, height: 57),
          const Radius.circular(5),
        ),
        Paint()..color = Colors.white,
      );
    }

    // 7) volume (hiasan)
    _drawSpeaker(c, Offset(_cardX + 44, _volY), const Color(0x80FFFFFF));
    _drawSpeaker(c, Offset(_cardX + 467, _volY), const Color(0xCCFFFFFF),
        waves: true);
    final vx = _cardX + 89;
    const vw = 354.0;
    c.drawRRect(
      RRect.fromRectAndRadius(
        Rect.fromLTWH(vx, _volY - 6, vw, 12),
        const Radius.circular(6),
      ),
      Paint()..color = const Color(0x40FFFFFF),
    );
    c.drawRRect(
      RRect.fromRectAndRadius(
        Rect.fromLTWH(vx, _volY - 6, vw * .52, 12),
        const Radius.circular(6),
      ),
      Paint()..color = const Color(0x8CFFFFFF),
    );

    // 8) pil kecil: ikon AirPlay + teks watermark (pengganti tulisan "iPhone")
    if (wm.isNotEmpty) {
      final tp = _tpOne(wm, 24, FontWeight.w600, Colors.white, maxWidth: 300);
      final pw = 20 + 30 + 9 + tp.width + 24;
      final px = (_cW - pw) / 2;
      c.drawRRect(
        RRect.fromRectAndRadius(
          Rect.fromLTWH(px, _pillY - 28.5, pw, 57),
          const Radius.circular(28.5),
        ),
        Paint()..color = const Color(0x3AFFFFFF),
      );
      _drawAirplay(c, Offset(px + 20 + 15, _pillY));
      tp.paint(c, Offset(px + 20 + 30 + 9, _pillY - tp.height / 2));
    }
  return rec.endRecording().toImage(_baseW, _baseH);
}

/// Tata letak teks judul. Bila lebarnya melebihi jendela -> marquee.
TextPainter _titleLayout(String raw) {
  final text = raw.length > 90 ? '${raw.substring(0, 90)}\u2026' : raw;
  return TextPainter(
    text: TextSpan(
      text: text,
      style: const TextStyle(
        fontSize: 31,
        fontWeight: FontWeight.w800,
        color: Colors.white,
        height: 1.1,
      ),
    ),
    textDirection: TextDirection.ltr,
  )..layout();
}

/// Satu frame marquee: jendela judul 384x44 dengan tepi kiri-kanan memudar
/// (digambar langsung di sini, bukan lewat filter FFmpeg). [t] = detik.
Future<Uint8List> _marqueeFrame(TextPainter tp, double t) {
  const lead = 26.0; // teks mulai setelah zona pudar kiri
  final period = tp.width + 90;
  final off = (math.max(t - _marqueeHold, 0) * _marqueeSpeed) % period;
  final y = (_titleH - tp.height) / 2;
  return _pngOf(_titleW.toInt(), _titleH.toInt(), (c) {
    const win = Rect.fromLTWH(0, 0, _titleW, _titleH);
    c.saveLayer(win, Paint());
    tp.paint(c, Offset(lead - off, y));
    tp.paint(c, Offset(lead - off + period, y));
    c.drawRect(
      win,
      Paint()
        ..blendMode = BlendMode.dstIn
        ..shader = ui.Gradient.linear(
          const Offset(0, 0),
          const Offset(_titleW, 0),
          const [
            Color(0x00000000),
            Color(0xFF000000),
            Color(0xFF000000),
            Color(0x00000000),
          ],
          const [0, .063, .937, 1],
        ),
    );
    c.restore();
  });
}

double _goertzel(Int16List x, int start, int n, double f, int sr) {
  final k = 2 * math.cos(2 * math.pi * f / sr);
  var s1 = 0.0, s2 = 0.0;
  for (var i = 0; i < n; i++) {
    final idx = start + i;
    final v = (idx >= 0 && idx < x.length) ? x[idx] / 32768.0 : 0.0;
    final s = v + k * s1 - s2;
    s2 = s1;
    s1 = s;
  }
  return math.sqrt(math.max(s1 * s1 + s2 * s2 - k * s1 * s2, 0.0));
}

void _rasterEq(Uint8List buf, List<double> lv) {
  buf.fillRange(0, buf.length, 0);
  const bw = 4.0, gap = 3.4;
  const total = 6 * bw + 5 * gap;
  final x0 = (_eqW - total) / 2;
  const cy = _eqH / 2;
  for (var b = 0; b < 6; b++) {
    final len = 4.5 + (_eqH - 5.0 - 4.5) * lv[b];
    final hl = math.max(0.0, len / 2 - bw / 2);
    final cx = x0 + b * (bw + gap) + bw / 2;
    final px0 = math.max(0, (cx - bw / 2 - 2).floor());
    final px1 = math.min(_eqW - 1, (cx + bw / 2 + 2).ceil());
    for (var y = 0; y < _eqH; y++) {
      final dy = math.max(0.0, (y + .5 - cy).abs() - hl);
      for (var x = px0; x <= px1; x++) {
        final dx = x + .5 - cx;
        final dist = math.sqrt(dx * dx + dy * dy) - bw / 2;
        final cov = (.5 - dist).clamp(0.0, 1.0).toDouble();
        if (cov <= 0) continue;
        final o = (y * _eqW + x) * 4;
        buf[o] = 255;
        buf[o + 1] = 255;
        buf[o + 2] = 255;
        buf[o + 3] = (cov * 235).round();
      }
    }
  }
}

/// Bar equalizer dihitung dari lagunya (6 pita frekuensi, bass -> treble),
/// dinormalisasi otomatis supaya selalu hidup, lalu ditulis sebagai video mentah.
/// Mengembalikan "envelope beat" (0..1) per frame untuk menggoyang kartu.
Future<List<double>> _writeEq(
  Int16List pcm,
  int sr,
  double fps,
  String path,
  void Function(double p) onProgress,
) async {
  final total = (pcm.length / sr * fps).ceil();
  final sink = File(path).openWrite();
  const centers = [60.0, 120.0, 240.0, 480.0, 960.0, 1900.0];
  const win = 512;
  final peak = List<double>.filled(6, 5.0);
  final h = List<double>.filled(6, 0.0);
  final inst = List<double>.filled(6, 0.0);
  final buf = Uint8List(_eqW * _eqH * 4);
  final env = <double>[];
  var avg = 0.0, e = 0.0;
  for (var n = 0; n < total; n++) {
    final center = (n / fps * sr).round();
    final start = center - win ~/ 2;
    for (var b = 0; b < 6; b++) {
      final mag = _goertzel(pcm, start, win, centers[b], sr) +
          _goertzel(pcm, start, win, centers[b] * 1.18, sr);
      peak[b] = math.max(peak[b] * .975, math.max(mag, 5.0));
      final lvl = math.min(
        1.0,
        math.pow((mag / peak[b]).clamp(0.0, 1.0), .95).toDouble() * 1.15,
      );
      inst[b] = lvl;
      h[b] += (lvl - h[b]) * (lvl > h[b] ? .85 : .32);
    }
    // pukulan bass: naik tiba-tiba dibanding rata-rata -> kartu bergoyang
    final bass = (inst[0] + inst[1]) / 2;
    avg += (bass - avg) * .12;
    final onset = (bass - avg).clamp(0.0, 1.0).toDouble();
    e = math.max(e * .80, onset * 2.4);
    env.add(math.min(1.0, e));

    _rasterEq(buf, h);
    sink.add(Uint8List.fromList(buf));
    if (n % 120 == 0) {
      onProgress(n / total);
      await Future<void>.delayed(Duration.zero);
    }
  }
  await sink.flush();
  await sink.close();
  return env;
}

/// Perintah untuk filter sendcmd: tiap frame, jendela potong (crop) digeser
/// sedikit (maks ~4 px) sebanding kekuatan beat -> kartu tampak bergoyang.
Future<void> _writeShakeCmds(
  List<double> env,
  double envFps,
  double dur,
  String path,
) async {
  final sb = StringBuffer();
  var lx = _ov, ly = _ov;
  final n = (dur * _cFps).ceil();
  for (var i = 0; i < n; i++) {
    final t = i / _cFps;
    final a = env.isEmpty
        ? 0.0
        : env[math.min(env.length - 1, (t * envFps).floor())];
    final x = _ov + (a * 4.5 * math.sin(i * 2.3)).round();
    final y = _ov + (a * 3.2 * math.cos(i * 1.7)).round();
    if (x == lx && y == ly) continue;
    lx = x;
    ly = y;
    sb.writeln('${t.toStringAsFixed(4)} crop@sh x $x, crop@sh y $y;');
  }
  if (sb.isEmpty) sb.writeln('0 crop@sh x $_ov;');
  await File(path).writeAsString(sb.toString());
}

class _CardCtl extends ChangeNotifier {
  _CardCtl(this.viewS);
  final double viewS;
  final TransformationController tc = TransformationController();
  final TextEditingController title = TextEditingController();
  final TextEditingController artist = TextEditingController();
  final TextEditingController wm = TextEditingController(text: _cardWmMemo);
  final ValueNotifier<String> status = ValueNotifier<String>('');
  final ValueNotifier<double> progress = ValueNotifier<double>(0);
  final ValueNotifier<bool> busyN = ValueNotifier<bool>(false);
  ui.Image? image;
  double cw = 0, ch = 0, k = 1;
  bool shake = true;
  void setShake(bool v) {
    shake = v;
    notifyListeners();
  }

  bool _busy = false;
  bool get busy => _busy;
  set busy(bool v) {
    _busy = v;
    busyN.value = v;
  }

  Future<void> pick() async {
    if (busy) return;
    final x = await ImagePicker().pickImage(source: ImageSource.gallery);
    if (x == null) return;
    final bytes = await x.readAsBytes();
    final buf = await ui.ImmutableBuffer.fromUint8List(bytes);
    final desc = await ui.ImageDescriptor.encoded(buf);
    final big = math.max(desc.width, desc.height);
    final codec = await desc.instantiateCodec(
      targetWidth: (big > 2400 && desc.width >= desc.height) ? 2400 : null,
      targetHeight: (big > 2400 && desc.height > desc.width) ? 2400 : null,
    );
    final fr = await codec.getNextFrame();
    desc.dispose();
    buf.dispose();
    image = fr.image;
    final iw = image!.width.toDouble();
    final ih = image!.height.toDouble();
    k = viewS / math.min(iw, ih);
    cw = iw * k;
    ch = ih * k;
    // mulai di tengah gambar
    tc.value = Matrix4.translationValues(-(cw - viewS) / 2, -(ch - viewS) / 2, 0);
    status.value = '';
    notifyListeners();
  }
}

class _CardProgress extends StatelessWidget {
  const _CardProgress({required this.ctl});
  final _CardCtl ctl;

  @override
  Widget build(BuildContext context) {
    return Material(
      type: MaterialType.transparency,
      child: SizedBox(
        height: 240,
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            ValueListenableBuilder<double>(
              valueListenable: ctl.progress,
              builder: (context, v, _) => Column(
                children: [
                  Text(
                    '${(v * 100).round()}%',
                    style: const TextStyle(
                      fontSize: 42,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  const SizedBox(height: 14),
                  ClipRRect(
                    borderRadius: BorderRadius.circular(6),
                    child: LinearProgressIndicator(
                      value: v,
                      minHeight: 8,
                      backgroundColor: _w(.15),
                      valueColor:
                          const AlwaysStoppedAnimation<Color>(Colors.white),
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 16),
            ValueListenableBuilder<String>(
              valueListenable: ctl.status,
              builder: (context, m, _) => Text(
                m,
                textAlign: TextAlign.center,
                style: const TextStyle(color: _muted, fontSize: 13.5),
              ),
            ),
            const SizedBox(height: 10),
            const Text(
              'Jangan tutup atau keluar dari aplikasi sampai selesai.',
              textAlign: TextAlign.center,
              style: TextStyle(color: _muted, fontSize: 12),
            ),
          ],
        ),
      ),
    );
  }
}

class _CardForm extends StatelessWidget {
  const _CardForm({required this.ctl});
  final _CardCtl ctl;

  @override
  Widget build(BuildContext context) {
    // Saat membuat video: tampilkan layar proses (tidak bisa di-scroll / ditutup).
    return ValueListenableBuilder<bool>(
      valueListenable: ctl.busyN,
      builder: (context, busy, _) => PopScope(
        canPop: !busy,
        child: busy ? _CardProgress(ctl: ctl) : _form(context),
      ),
    );
  }

  Widget _form(BuildContext context) {
    final s = ctl.viewS;
    return Material(
      type: MaterialType.transparency,
      child: ConstrainedBox(
        constraints: BoxConstraints(
          maxHeight: MediaQuery.of(context).size.height * .6,
        ),
        child: SingleChildScrollView(
          child: AnimatedBuilder(
            animation: ctl,
            builder: (context, _) => Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                const SizedBox(height: 6),
                Center(
                  child: ctl.image == null
                      ? Container(
                          width: s,
                          height: s,
                          decoration: BoxDecoration(
                            color: _w(.07),
                            borderRadius: BorderRadius.circular(22),
                          ),
                          child: const Icon(Icons.image_outlined,
                              size: 46, color: _muted),
                        )
                      : ClipRRect(
                          borderRadius: BorderRadius.circular(22),
                          child: SizedBox(
                            width: s,
                            height: s,
                            child: InteractiveViewer(
                              transformationController: ctl.tc,
                              constrained: false,
                              minScale: 1,
                              maxScale: 5,
                              boundaryMargin: EdgeInsets.zero,
                              child: SizedBox(
                                width: ctl.cw,
                                height: ctl.ch,
                                child: RawImage(
                                  image: ctl.image,
                                  fit: BoxFit.fill,
                                  filterQuality: FilterQuality.medium,
                                ),
                              ),
                            ),
                          ),
                        ),
                ),
                const SizedBox(height: 8),
                Text(
                  ctl.image == null
                      ? 'Pilih gambar sampul (bebas panjang atau lebar).'
                      : 'Geser dan cubit untuk mengatur potongan 1:1.',
                  textAlign: TextAlign.center,
                  style: const TextStyle(color: _muted, fontSize: 12.5),
                ),
                const SizedBox(height: 10),
                TpPressable(
                  onTap: ctl.pick,
                  child: Container(
                    height: 44,
                    alignment: Alignment.center,
                    decoration: BoxDecoration(
                      color: _w(.10),
                      borderRadius: BorderRadius.circular(22),
                      border: Border.all(color: _w(.16)),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        const Icon(Icons.photo_library_rounded, size: 18),
                        const SizedBox(width: 8),
                        Text(
                          ctl.image == null ? 'Pilih gambar' : 'Ganti gambar',
                          style: const TextStyle(fontWeight: FontWeight.w600),
                        ),
                      ],
                    ),
                  ),
                ),
                const SizedBox(height: 12),
                TextField(
                  controller: ctl.title,
                  decoration: _fieldDeco('Nama musik'),
                ),
                const SizedBox(height: 10),
                TextField(
                  controller: ctl.artist,
                  decoration: _fieldDeco('Nama penulis'),
                ),
                const SizedBox(height: 10),
                TextField(
                  controller: ctl.wm,
                  decoration: _fieldDeco('Watermark (pengganti "iPhone")'),
                ),
                const SizedBox(height: 6),
                Row(
                  children: [
                    const Expanded(
                      child: Text('Goyang kartu mengikuti beat',
                          style: TextStyle(fontSize: 14)),
                    ),
                    CupertinoSwitch(
                      value: ctl.shake,
                      onChanged: ctl.setShake,
                    ),
                  ],
                ),
                ValueListenableBuilder<String>(
                  valueListenable: ctl.status,
                  builder: (context, v, _) => v.isEmpty
                      ? const SizedBox(height: 4)
                      : Padding(
                          padding: const EdgeInsets.only(top: 10, left: 2),
                          child: Text(v,
                              style: const TextStyle(
                                  color: _muted, fontSize: 13)),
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

Future<void> openCardMaker(BuildContext host, LibItem item) {
  if (_cardOpen) return Future.value();
  _cardOpen = true;
  final viewS = math.min(280.0, MediaQuery.of(host).size.width - 150);
  final ctl = _CardCtl(viewS);

  Future<void> run() async {
    if (ctl.busy) return;
    if (ctl.image == null) {
      ctl.status.value = 'Pilih gambar dulu.';
      return;
    }
    final title = ctl.title.text.trim();
    if (title.isEmpty) {
      ctl.status.value = 'Isi nama musik dulu.';
      return;
    }
    ctl.status.value = '';
    ctl.progress.value = 0;
    ctl.busy = true;
    _cardWmMemo = ctl.wm.text.trim();
    final tmp = await getTemporaryDirectory();
    final dir = Directory(
        '${tmp.path}/card-${DateTime.now().millisecondsSinceEpoch}');
    Timer? poll;
    var failed = false;
    try {
      await dir.create(recursive: true);
      void prog(double v, String m) {
        ctl.progress.value = v.clamp(0.0, 1.0).toDouble();
        ctl.status.value = m;
      }

      prog(.02, 'Mengatur gambar...');
      final cover =
          await _cropSquare(ctl.image!, ctl.tc.value, ctl.viewS, ctl.k, 1080);

      prog(.05, 'Menggambar kartu...');
      final tpTitle = _titleLayout(title);
      final marquee = tpTitle.width > _titleW;
      final baseImg = await _renderBaseImage(
          cover, ctl.artist.text.trim(), _cardWmMemo, marquee ? null : tpTitle);
      final basePng = await baseImg.toByteData(format: ui.ImageByteFormat.png);
      baseImg.dispose();
      await File('${dir.path}/base.png')
          .writeAsBytes(basePng!.buffer.asUint8List());

      prog(.10, 'Membaca audio...');
      final src = await _resolveItemFile(item);
      final pcmPath = '${dir.path}/audio.pcm';
      await _runFfmpeg([
        '-y', '-i', src.path, '-vn', '-ac', '1', '-ar', '8000',
        '-f', 's16le', pcmPath,
      ]);
      final bytes = await File(pcmPath).readAsBytes();
      final even = bytes.length - (bytes.length % 2);
      final pcm = Int16List.sublistView(bytes, 0, even);
      final dur = pcm.length / 8000.0;
      if (dur < 1) throw Exception('Audio terlalu pendek atau tidak terbaca');

      prog(.16, 'Menyesuaikan beat dengan lagu...');
      final env = await _writeEq(pcm, 8000, 20, '${dir.path}/eq.raw', (p) {
        prog(.16 + .24 * p, 'Menyesuaikan beat dengan lagu...');
      });
      if (ctl.shake) {
        await _writeShakeCmds(env, 20, dur, '${dir.path}/cmds.txt');
      }

      if (marquee) {
        prog(.40, 'Membuat judul bergerak...');
        final nm = (dur * 20).ceil();
        for (var i = 0; i < nm; i++) {
          await File('${dir.path}/m_${i.toString().padLeft(5, '0')}.png')
              .writeAsBytes(await _marqueeFrame(tpTitle, i / 20));
          if (i % 60 == 0) prog(.40 + .03 * (i / nm), 'Membuat judul bergerak...');
        }
      }

      // Progress (kapsul abu, kedua ujung bulat) + label waktu digambar dalam
      // satu gambar per 0,25 detik -> tidak perlu filter mask/geser yang rumit.
      prog(.43, 'Membuat progress dan label waktu...');
      final nStrip = (dur * 4).ceil();
      for (var i = 0; i < nStrip; i++) {
        final sec = i ~/ 4;
        final left =
            _tpOne(_mmss(sec), 17, FontWeight.w600, const Color(0xB3FFFFFF));
        final right = _tpOne('-${_mmss(math.max(0, (dur - sec).round()))}', 17,
            FontWeight.w600, const Color(0xB3FFFFFF));
        final fw = _progW * (i / 4) / dur;
        final labelTop = 26.0 + (24 - left.height) / 2;
        final png = await _pngOf(_progW.toInt(), 50, (c) {
          if (fw >= 1) {
            c.drawRRect(
              RRect.fromRectAndRadius(
                Rect.fromLTWH(0, 0, math.min(fw, _progW), _progH),
                Radius.circular(math.min(4.5, fw / 2)),
              ),
              Paint()..color = const Color(0xC8D4D4D4),
            );
          }
          left.paint(c, Offset(0, labelTop));
          right.paint(c, Offset(_progW - right.width, labelTop));
        });
        await File('${dir.path}/s_${i.toString().padLeft(5, '0')}.png')
            .writeAsBytes(png);
        if (i % 40 == 0) {
          prog(.43 + .03 * (i / nStrip), 'Membuat progress dan label waktu...');
        }
      }

      // ---- susun video: semua ditempel langsung di atas video yuv420p
      final d = dur.toStringAsFixed(3);
      final sx = (_progX + _ov).round(), sy = (_progY + _ov).round();
      final tx = (_titleX + _ov).round(), ty = (_titleY + _ov).round();
      final ex = (_eqX + _ov).round(), ey = (_eqY + _ov).round();
      String graph(bool shake) => <String>[
            '[0:v]format=yuv420p[b0]',
            '[b0][3:v]overlay=$sx:$sy:format=auto[v1]',
            if (marquee)
              '[v1][4:v]overlay=$tx:$ty:format=auto[v3]'
            else
              '[v1]copy[v3]',
            '[v3][2:v]overlay=$ex:$ey:format=auto[v4]',
            if (shake)
              '[v4]sendcmd=f=${dir.path}/cmds.txt,crop@sh=w=$_cW:h=$_cH:x=$_ov:y=$_ov[v]'
            else
              '[v4]crop=w=$_cW:h=$_cH:x=$_ov:y=$_ov[v]',
          ].join(';');

      final out = '${dir.path}/card.mp4';
      final progFile = File('${dir.path}/ff.txt');
      List<String> ffArgs(bool shake) => [
            '-y',
            '-loop', '1', '-framerate', '$_cFps', '-i', '${dir.path}/base.png',
            '-i', src.path,
            '-f', 'rawvideo', '-pixel_format', 'rgba',
            '-video_size', '${_eqW}x$_eqH', '-framerate', '20',
            '-i', '${dir.path}/eq.raw',
            '-framerate', '4', '-start_number', '0',
            '-i', '${dir.path}/s_%05d.png',
            if (marquee) ...[
              '-framerate', '20', '-start_number', '0',
              '-i', '${dir.path}/m_%05d.png',
            ],
            '-progress', progFile.path, '-nostats',
            '-filter_complex', graph(shake),
            '-map', '[v]', '-map', '1:a:0',
            '-t', d,
            '-c:v', 'libx264', '-preset', 'ultrafast', '-crf', '27',
            '-g', '48', '-pix_fmt', 'yuv420p',
            '-c:a', 'aac', '-b:a', '192k',
            '-movflags', '+faststart',
            out,
          ];

      prog(.47, 'Membuat video...');
      // kemajuan encode dibaca dari file -progress milik FFmpeg
      final re = RegExp(r'out_time_us=(\d+)');
      poll = Timer.periodic(const Duration(milliseconds: 700), (_) {
        try {
          final txt = progFile.readAsStringSync();
          final ms = re.allMatches(txt).toList();
          if (ms.isEmpty) return;
          final sec = int.parse(ms.last.group(1)!) / 1e6;
          final f = (sec / dur).clamp(0.0, 1.0).toDouble();
          prog(.47 + .51 * f, 'Membuat video... ${(f * 100).round()}%');
        } catch (_) {}
      });
      try {
        await _runFfmpeg(ffArgs(ctl.shake));
      } catch (e) {
        if (!ctl.shake) rethrow;
        // goyang gagal di perangkat ini -> ulangi tanpa goyang
        prog(.47, 'Goyang gagal, mengulang tanpa goyang...');
        await _runFfmpeg(ffArgs(false));
      }
      poll.cancel();
      final of = File(out);
      if (!await of.exists() || await of.length() == 0) {
        throw Exception('Video tidak terbentuk');
      }

      prog(.98, 'Menyimpan...');
      final safe = title
          .replaceAll(RegExp(r'[\\/:*?"<>|]'), ' ')
          .trim();
      final shortName = safe.length > 60 ? safe.substring(0, 60) : safe;
      const sub = 'Toolpack/Kartu';
      final name = 'Kartu - $shortName.mp4';
      final r = await _native.invokeMapMethod<String, String>('save', {
        'path': out,
        'sub': sub,
        'name': name,
        'mime': 'video/mp4',
      });
      prog(1, 'Selesai');
      _savedHook?.call(LibItem(
        name: r?['name'] ?? name,
        path: r?['path'] ?? '',
        uri: r?['uri'] ?? '',
        kind: 'video',
        folder: sub,
      ));
      if (host.mounted) Navigator.of(host).pop();
    } catch (e) {
      failed = true;
      ctl.status.value = 'Gagal: $e';
    } finally {
      poll?.cancel();
      ctl.busy = false; // gagal -> kembali ke formulir (pesan galat tampil)
      if (!failed) ctl.status.value = '';
      try {
        await dir.delete(recursive: true);
      } catch (_) {}
    }
  }

  return GlassDialog.show<void>(
    context: host,
    title: 'Buat kartu',
    message: item.name,
    content: _CardForm(ctl: ctl),
    actions: [
      GlassDialogAction(label: 'Buat', isPrimary: true, onPressed: run),
      GlassDialogAction(
        label: 'Batal',
        onPressed: () {
          if (!ctl.busy) Navigator.of(host).pop();
        },
      ),
    ],
  ).whenComplete(() {
    _cardOpen = false;
    Future.delayed(const Duration(seconds: 1), () {
      ctl.tc.dispose();
      ctl.title.dispose();
      ctl.artist.dispose();
      ctl.wm.dispose();
      ctl.dispose();
    });
  });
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
    required this.onEdit,
    required this.onRestore,
  });
  final List<LibItem> items;
  final void Function(LibItem item) onSaved;
  final void Function(LibItem item) onOpen;
  final void Function(LibItem item) onEdit;
  final void Function(LibItem item) onRestore;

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
                    return tpItemMenu(
                      item: it,
                      radius: 26,
                      onOpen: widget.onOpen,
                      onEdit: widget.onEdit,
                      onRestore: widget.onRestore,
                      child: TpPressable(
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
  const LibraryPage({
    super.key,
    required this.items,
    required this.onOpen,
    required this.onEdit,
    required this.onRestore,
    required this.onRefresh,
  });
  final List<LibItem> items;
  final void Function(LibItem item) onOpen;
  final void Function(LibItem item) onEdit;
  final void Function(LibItem item) onRestore;
  final Future<void> Function() onRefresh;

  @override
  Widget build(BuildContext context) {
    // ListView.builder: hanya item yang terlihat yang dibangun (anti lag).
    return ListView.builder(
      primary: false,
      padding: _pagePadding(context),
      itemCount: 2 + (items.isEmpty ? 1 : items.length),
      itemBuilder: (context, i) {
        if (i == 0) {
          return TpAppear(
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Expanded(child: _Title('Pustaka')),
                GlassIconButton(
                  icon: const Icon(Icons.refresh_rounded),
                  onPressed: () => onRefresh(),
                ),
              ],
            ),
          );
        }
        if (i == 1) {
          return const TpAppear(
            delay: 60,
            child: Padding(
              padding: EdgeInsets.only(bottom: 12),
              child: Text(
                'Ketuk untuk memutar. Tekan lama untuk edit.',
                style: TextStyle(color: _muted),
              ),
            ),
          );
        }
        if (items.isEmpty) {
          return const TpAppear(
            delay: 120,
            child: _Card(
              padding: EdgeInsets.zero,
              child: ListTile(title: Text('Belum ada unduhan.')),
            ),
          );
        }
        final it = items[i - 2];
        return tpItemMenu(
          item: it,
          radius: 28,
          onOpen: onOpen,
          onEdit: onEdit,
          onRestore: onRestore,
          child: TpPressable(
            onTap: () => onOpen(it),
            child: _Card(
              padding: EdgeInsets.zero,
              child: ListTile(
                leading: Icon(_kindIcon(it.kind)),
                title: Text(
                  it.name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
                subtitle: Text(
                  'Download/${it.folder}',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
                trailing: const Icon(Icons.play_circle_outline_rounded),
              ),
            ),
          ),
        );
      },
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
                  title: Text('Toolbox v1.5 (Flutter native)'),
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
// TikTok downloader (API tikwm)
// ===========================================================================

/// Judul kecil untuk kelompok opsi.
class _OptionHeader extends StatelessWidget {
  const _OptionHeader({required this.text});
  final String text;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(6, 10, 0, 8),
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
}

/// Daftar pilihan + centang (dipakai untuk warna video dan gaya suara).
class _PickRows extends StatelessWidget {
  const _PickRows({
    required this.names,
    required this.descs,
    required this.selected,
    required this.onPick,
  });
  final List<String> names;
  final List<String> descs;
  final int selected;
  final void Function(int index) onPick;

  @override
  Widget build(BuildContext context) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        for (var i = 0; i < names.length; i++)
          GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: () {
              HapticFeedback.selectionClick();
              onPick(i);
            },
            child: Container(
              padding: const EdgeInsets.symmetric(vertical: 10),
              decoration: BoxDecoration(
                border: Border(top: BorderSide(color: _w(.10))),
              ),
              child: Row(
                children: [
                  SizedBox(
                    width: 34,
                    child: selected == i
                        ? const Icon(Icons.check_rounded, size: 22)
                        : null,
                  ),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          names[i],
                          style: const TextStyle(
                            fontSize: 17,
                            fontWeight: FontWeight.w500,
                          ),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          descs[i],
                          style: const TextStyle(fontSize: 13, color: _muted),
                        ),
                      ],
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

/// Isi dialog "Tempo dan nada": dua slider.
class _TempoBody extends StatelessWidget {
  const _TempoBody({required this.edit});
  final EditSpec edit;

  Widget _label(String a, String b) => Padding(
        padding: const EdgeInsets.only(top: 6, bottom: 2),
        child: Text.rich(
          TextSpan(
            children: [
              TextSpan(
                text: '$a ',
                style: const TextStyle(
                  fontSize: 17,
                  fontWeight: FontWeight.w700,
                ),
              ),
              TextSpan(text: b, style: const TextStyle(fontSize: 17)),
            ],
          ),
        ),
      );

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: edit,
      builder: (context, _) => Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _label('Tempo', '${edit.tempo.toStringAsFixed(2)}×'),
          SizedBox(
            width: double.infinity,
            child: CupertinoSlider(
              value: edit.tempo,
              min: 0.5,
              max: 2.0,
              divisions: 30,
              activeColor: Colors.white,
              onChanged: (v) => edit.update(tempo: v),
            ),
          ),
          const SizedBox(height: 8),
          _label('Nada', '${edit.semis.round()} semiton'),
          SizedBox(
            width: double.infinity,
            child: CupertinoSlider(
              value: edit.semis,
              min: -12,
              max: 12,
              divisions: 24,
              activeColor: Colors.white,
              onChanged: (v) => edit.update(semis: v),
            ),
          ),
          const SizedBox(height: 8),
          _label('Volume', '${(edit.volume * 100).round()}%'),
          SizedBox(
            width: double.infinity,
            child: CupertinoSlider(
              value: edit.volume,
              min: 0,
              max: 3.0,
              divisions: 60,
              activeColor: Colors.white,
              onChanged: (v) => edit.update(volume: v),
            ),
          ),
          const SizedBox(height: 8),
          _label('Bass',
              '${edit.bass >= 0 ? '+' : ''}${edit.bass.round()} dB'),
          SizedBox(
            width: double.infinity,
            child: CupertinoSlider(
              value: edit.bass,
              min: -10,
              max: 15,
              divisions: 25,
              activeColor: Colors.white,
              onChanged: (v) => edit.update(bass: v),
            ),
          ),
        ],
      ),
    );
  }
}

class TikTokCard extends StatefulWidget {
  const TikTokCard({super.key, required this.onSaved});
  final void Function(LibItem item) onSaved;

  @override
  State<TikTokCard> createState() => _TikTokCardState();
}

class _TikTokCardState extends State<TikTokCard> {
  final _url = TextEditingController();
  final _wmText = TextEditingController();
  final EditSpec _edit = EditSpec();
  final Map<String, File> _cache = {};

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

  @override
  void initState() {
    super.initState();
    _edit.addListener(_onEdit);
  }

  void _onEdit() {
    if (mounted) setState(() {});
  }

  void expand() {
    if (!_open) setState(() => _open = true);
  }

  @override
  void dispose() {
    _edit.removeListener(_onEdit);
    _edit.dispose();
    _url.dispose();
    _wmText.dispose();
    super.dispose();
  }

  String _abs(Object? u) {
    final s = (u ?? '').toString();
    return s.startsWith('/') ? 'https://www.tikwm.com$s' : s;
  }

  String _id() => (_d?['id'] ?? 'x').toString();

  // ------------------------------------------------------------------ cek

  Future<void> _check() async {
    final u = _url.text.trim();
    if (u.isEmpty) {
      setState(() => _status = 'Masukkan link dulu.');
      return;
    }
    _edit.resetAll();
    _cache.clear();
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

  // ------------------------------------------------------------ unduh/cache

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
        if (total > 0 && mounted && _downloading) {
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

  Future<File> _cached(String key, String url, String name) async {
    final k = '${_id()}-$key';
    final hit = _cache[k];
    if (hit != null && await hit.exists()) return hit;
    final f = await _fetchTo(url, name);
    _cache[k] = f;
    return f;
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

  Future<Size> _videoSize(File f) async {
    final c = VideoPlayerController.file(f);
    try {
      await c.initialize();
      return c.value.size;
    } finally {
      await c.dispose();
    }
  }

  /// Watermark teks digambar di Flutter menjadi PNG, lalu ditempel FFmpeg.
  Future<File> _wmPng(String text, Size size) async {
    final base = size.shortestSide <= 0 ? 720.0 : size.shortestSide;
    final fs = math.max(24.0, base * .045);
    final tp = TextPainter(
      text: TextSpan(
        text: text,
        style: TextStyle(
          color: const Color(0xE6FFFFFF),
          fontSize: fs,
          fontWeight: FontWeight.w800,
          shadows: const [
            Shadow(color: Color(0xB3000000), blurRadius: 4, offset: Offset(2, 2)),
          ],
        ),
      ),
      textDirection: TextDirection.ltr,
    )..layout();
    const pad = 8.0;
    final w = (tp.width + pad * 2).ceil();
    final h = (tp.height + pad * 2).ceil();
    final rec = ui.PictureRecorder();
    final canvas = Canvas(rec);
    tp.paint(canvas, const Offset(pad, pad));
    final img = await rec.endRecording().toImage(w, h);
    final data = await img.toByteData(format: ui.ImageByteFormat.png);
    final dir = await getTemporaryDirectory();
    final f = File('${dir.path}/wm-${DateTime.now().millisecondsSinceEpoch}.png');
    await f.writeAsBytes(data!.buffer.asUint8List());
    return f;
  }

  // ----------------------------------------------------------- proses edit

  /// Membuat file hasil edit. preview = true: hanya 12 detik pertama, kecil.
  Future<void> _produce(
    String out, {
    required bool preview,
    void Function(String)? status,
  }) async {
    final d = _d!;
    final id = _id();
    final e = _edit;
    final af = e.audioFilter();
    final look = e.lookFilter();
    final speed = e.speed;
    final lim = preview ? <String>['-t', '12'] : <String>[];
    void st(String m) => status?.call(m);

    if (_mode == 1) {
      st('Menyiapkan musik...');
      final music = await _cached('m', _abs(d['music']), 'music-$id.mp3');
      st('Memproses suara (FFmpeg)...');
      await _ffmpeg([
        '-y',
        '-i',
        music.path,
        '-vn',
        if (af != null) ...['-af', af],
        '-c:a',
        'aac',
        '-b:a',
        '192k',
        ...lim,
        out,
      ]);
      return;
    }

    if (_mode == 2) {
      st('Menyiapkan cover & musik...');
      final cover = await _cached('c', _abs(d['cover']), 'cover-$id.jpg');
      final music = await _cached('m', _abs(d['music']), 'music-$id.mp3');
      st('Menggabungkan (FFmpeg)...');
      final vf = <String>[
        if (look != null) look,
        'scale=trunc(iw/2)*2:trunc(ih/2)*2',
      ];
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
        '-vf',
        vf.join(','),
        '-c:v',
        'libx264',
        '-tune',
        'stillimage',
        '-preset',
        'ultrafast',
        '-crf',
        preview ? '30' : '28',
        '-pix_fmt',
        'yuv420p',
        '-r',
        '24',
        if (af != null) ...['-af', af],
        '-c:a',
        'aac',
        '-b:a',
        '192k',
        '-shortest',
        ...lim,
        out,
      ]);
      return;
    }

    // Video
    final tiktokWm = _wm == 1;
    st('Menyiapkan video...');
    final video = await _cached(
      tiktokWm ? 'wv' : 'v',
      tiktokWm ? _abs(d['wmplay']) : _abs(d['hdplay'] ?? d['play']),
      tiktokWm ? 'wm-$id.mp4' : 'in-$id.mp4',
    );
    final post = <String>[
      if ((speed - 1).abs() > .0005) 'setpts=PTS/${speed.toStringAsFixed(4)}',
      if (preview) 'scale=-2:480',
    ];
    final customWm = _wm == 2 && _wmText.text.trim().isNotEmpty;
    final needsVideo = look != null || customWm || post.isNotEmpty;
    final vArgs = needsVideo
        ? [
            '-c:v',
            'libx264',
            '-preset',
            'ultrafast',
            '-crf',
            preview ? '30' : '24',
            '-pix_fmt',
            'yuv420p',
          ]
        : ['-c:v', 'copy'];
    final aArgs = af != null
        ? ['-af', af, '-c:a', 'aac', '-b:a', '192k']
        : ['-c:a', 'copy'];

    if (customWm) {
      st('Membuat watermark...');
      final size = await _videoSize(video);
      final png = await _wmPng(_wmText.text.trim(), size);
      final pre = look ?? 'null';
      final fc = '[0:v]$pre[a];[a][1:v]overlay=W-w-28:H-h-40[b];'
          '[b]${post.isEmpty ? 'null' : post.join(',')}[v]';
      st('Memproses (FFmpeg)...');
      await _ffmpeg([
        '-y',
        '-i',
        video.path,
        '-i',
        png.path,
        '-filter_complex',
        fc,
        '-map',
        '[v]',
        '-map',
        '0:a?',
        ...vArgs,
        ...aArgs,
        ...lim,
        out,
      ]);
    } else {
      final vf = <String>[if (look != null) look, ...post];
      st('Memproses (FFmpeg)...');
      await _ffmpeg([
        '-y',
        '-i',
        video.path,
        if (vf.isNotEmpty) ...['-vf', vf.join(',')],
        ...vArgs,
        ...aArgs,
        ...lim,
        out,
      ]);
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
      name: r?['name'] ?? name,
      path: r?['path'] ?? '',
      uri: r?['uri'] ?? '',
      kind: kind,
      folder: sub,
    );
  }

  Future<void> _download() async {
    final d = _d;
    if (d == null || !_canDownload) return;
    final id = _id();
    setState(() {
      _downloading = true;
      _progress = 0;
      _status = 'Mengunduh...';
    });
    try {
      final tmp = await getTemporaryDirectory();
      final customWm = _mode == 0 && _wm == 2;
      final edited = _mode == 2 ||
          _edit.soundChanged ||
          (_mode != 1 && _edit.lookChanged) ||
          customWm;
      final LibItem item;

      if (_mode == 0 && !edited) {
        final tiktokWm = _wm == 1;
        final src =
            tiktokWm ? _abs(d['wmplay']) : _abs(d['hdplay'] ?? d['play']);
        final name = tiktokWm ? 'tiktok-wm-$id.mp4' : 'tiktok-$id.mp4';
        final f = await _cached(tiktokWm ? 'wv' : 'v', src, name);
        item = await _save(
            f, 'Toolpack/TikTok/Video', name, 'video/mp4', 'video');
      } else if (_mode == 1 && !edited) {
        final name = 'tiktok-$id.mp3';
        final f = await _cached('m', _abs(d['music']), name);
        item = await _save(
            f, 'Toolpack/TikTok/Musik', name, 'audio/mpeg', 'audio');
      } else {
        final name = _mode == 1
            ? 'tiktok-$id-edit.m4a'
            : (_mode == 2
                ? 'tiktok-$id-cover-musik.mp4'
                : 'tiktok-$id-edit.mp4');
        final out = '${tmp.path}/$name';
        await _produce(
          out,
          preview: false,
          status: (m) {
            if (mounted) {
              setState(() {
                _progress = null;
                _status = m;
              });
            }
          },
        );
        final sub = _mode == 1
            ? 'Toolpack/TikTok/Musik'
            : (_mode == 2
                ? 'Toolpack/TikTok/Cover-Musik'
                : 'Toolpack/TikTok/Video');
        item = await _save(
          File(out),
          sub,
          name,
          _mode == 1 ? 'audio/mp4' : 'video/mp4',
          _mode == 1 ? 'audio' : 'video',
        );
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

  // ------------------------------------------------------------------ UI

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
                // Video: opsi watermark
                TpReveal(
                  show: _mode == 0,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      const _OptionHeader(text: 'Opsi video · watermark'),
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
                // Cover + musik
                TpReveal(
                  show: _mode == 2,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      const Padding(
                        padding: EdgeInsets.only(left: 6, top: 12),
                        child: Text(
                          'Cover asli digabung dengan musik menjadi satu video.\n'
                          'Untuk ganti warna atau suara, tekan lama hasil unduhan.',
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
