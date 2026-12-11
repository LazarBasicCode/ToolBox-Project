import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;
import 'dart:ui' show ImageFilter;

import 'package:audio_service/audio_service.dart' as asv;
import 'package:ffmpeg_kit_flutter_new_min_gpl/ffmpeg_kit.dart';
import 'package:flutter/cupertino.dart' show CupertinoSlider, CupertinoSwitch;
import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart' show Ticker;
import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;
import 'package:image_picker/image_picker.dart';
import 'package:just_audio/just_audio.dart' as ja;
import 'package:liquid_glass_easy/liquid_glass_easy.dart' as lge;
import 'package:liquid_glass_widgets/liquid_glass_widgets.dart';
import 'package:path_provider/path_provider.dart';
import 'package:video_player/video_player.dart';
import 'package:youtube_explode_dart/youtube_explode_dart.dart'
    show
        YoutubeExplode,
        StreamInfo,
        AudioOnlyStreamInfo,
        VideoOnlyStreamInfo,
        MuxedStreamInfo,
        StreamManifest,
        YoutubeApiClient;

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

  String get key => '$folder/$name';

  /// Foto profil pembuat (cover). Kosong bila tidak ada.
  String get coverPath => _Meta.of(key)?['cover'] ?? '';

  String get shownTitle {
    final t = _Meta.of(key)?['title'] ?? '';
    if (t.isNotEmpty) return t;
    final d = name.lastIndexOf('.');
    return d > 0 ? name.substring(0, d) : name;
  }

  String get shownArtist {
    final a = _Meta.of(key)?['author'] ?? '';
    if (a.isNotEmpty) return a;
    final parts = folder.split('/');
    return parts.length > 1 ? parts[1] : 'Toolbox';
  }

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
  double bass = 0; // dB, -10..+15
  double volume = 1.0; // 0..2 (0%..200%)

  bool get soundChanged =>
      style != 0 ||
      (tempo - 1).abs() > .001 ||
      semis.abs() > .001 ||
      bass.abs() > .05 ||
      (volume - 1).abs() > .005;
  bool get lookChanged => look != 0;
  bool get changed => soundChanged || lookChanged;

  /// Gaya yang butuh efek gema/putar (tidak bisa real-time): dirender di
  /// belakang layar. Tempo, nada, bass, volume dan Lo-fi langsung real-time.
  static const Set<int> _fxRender = {2, 5, 6};
  bool get needsFx => _fxRender.contains(style);
  String? fxFilter() => needsFx ? _styles[style].fx.join(',') : null;

  /// Bagian yang harus dirender (tidak bisa real-time). Tempo dan nada selalu
  /// real-time. Bila efek bawaan Android mati ([bassVol] true), bass, penguatan
  /// volume (>100%) dan Lo-fi ikut dirender.
  String? renderFilter({required bool bassVol}) {
    final parts = <String>[];
    if (needsFx || (bassVol && style == 4)) parts.addAll(_styles[style].fx);
    if (bassVol) {
      if (bass.abs() > .05) parts.add('bass=g=${bass.toStringAsFixed(1)}');
      if (volume > 1.005) parts.add('volume=${volume.toStringAsFixed(2)}');
      if (bass > .05 || volume > 1.005) {
        parts.add('alimiter=limit=0.95:level=0');
      }
    }
    return parts.isEmpty ? null : parts.join(',');
  }

  /// Kecepatan total (gaya x tempo). Video dipercepat/diperlambat sama persis.
  double get speed => _styles[style].speed * tempo;
  double get pitch =>
      _styles[style].pitch * math.pow(2, semis / 12).toDouble();

  void update({
    int? style,
    double? tempo,
    double? semis,
    int? look,
    double? bass,
    double? volume,
  }) {
    if (style != null) this.style = style;
    if (tempo != null) this.tempo = tempo;
    if (semis != null) this.semis = semis;
    if (look != null) this.look = look;
    if (bass != null) this.bass = bass;
    if (volume != null) this.volume = volume;
    notifyListeners();
  }

  void resetTempo() {
    tempo = 1.0;
    semis = 0;
    notifyListeners();
  }

  void resetMix() {
    bass = 0;
    volume = 1.0;
    notifyListeners();
  }

  void resetAll() {
    style = 0;
    tempo = 1.0;
    semis = 0;
    look = 0;
    bass = 0;
    volume = 1.0;
    notifyListeners();
  }

  /// Rantai filter audio: nada & kecepatan (asetrate + atempo), efek gaya,
  /// lalu bass dan volume. Limiter dipasang bila suara diperkeras supaya
  /// tidak pecah (clipping).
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
    if (bass.abs() > .05) parts.add('bass=g=${bass.toStringAsFixed(1)}');
    if ((volume - 1).abs() > .005) {
      parts.add('volume=${volume.toStringAsFixed(2)}');
    }
    if (bass > .05 || volume > 1.005) parts.add('alimiter=limit=0.95:level=0');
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
  await _initSafety();
  WidgetsBinding.instance.addObserver(_SafetyObs());
  try {
    if (_noNotif) throw Exception('notifikasi dimatikan (mode aman)');
    final h = _TbHandler();
    await asv.AudioService.init(
      builder: () => h,
      config: const asv.AudioServiceConfig(
        androidNotificationChannelId: 'com.toolbox.toolbox_app.playback',
        androidNotificationChannelName: 'Pemutar musik',
        androidNotificationChannelDescription:
            'Kontrol pemutar di notifikasi dan island',
        // tetap tampil (cover + tombol) saat dijeda, tidak hilang dari island
        androidStopForegroundOnPause: false,
      ),
    );
    _hub.addListener(h.sync);
    _diagNotif = 'aktif';
  } catch (e) {
    // tanpa notifikasi pun pemutar tetap jalan
    _diagNotif = _noNotif ? 'mati (mode aman)' : 'gagal: $e';
  }
  runApp(
    LiquidGlassWidgets.wrap(
      child: const ToolboxApp(),
      adaptiveQuality: true,
      brightnessResolver: Theme.maybeBrightnessOf,
    ),
  );
}

class ToolboxApp extends StatelessWidget {
  const ToolboxApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      navigatorKey: _navKey,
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
  // pagi = ungu, siang = biru, sore = oranye, malam = ungu gelap
  const keys = <double>[0, 4.5, 6, 9, 11, 15, 16.5, 18, 19.5, 24];
  const cols = <Color>[
    Color(0xFF2B1055), // malam: ungu gelap
    Color(0xFF2B1055),
    Color(0xFF8B5CF6), // pagi: ungu
    Color(0xFF8B5CF6),
    Color(0xFF2F8CFF), // siang: biru
    Color(0xFF2F8CFF),
    Color(0xFFFF8A3D), // sore: oranye
    Color(0xFFFF8A3D),
    Color(0xFF2B1055), // malam: ungu gelap
    Color(0xFF2B1055),
  ];
  for (var i = 0; i < keys.length - 1; i++) {
    if (h <= keys[i + 1]) {
      final f = (h - keys[i]) / (keys[i + 1] - keys[i]);
      return Color.lerp(cols[i], cols[i + 1], f)!;
    }
  }
  return cols.last;
}

/// Latar abu-abu gelap polos; hanya bagian atas diberi gradasi warna langit
/// yang berubah sesuai jam.
class TpBackdrop extends StatelessWidget {
  const TpBackdrop({super.key, required this.now});
  final DateTime now;

  @override
  Widget build(BuildContext context) {
    final sky = _skyColor(now);
    final h = MediaQuery.of(context).size.height;
    return RepaintBoundary(
      child: Stack(
        fit: StackFit.expand,
        children: [
          const ColoredBox(color: Color(0xFF0B0C0E)),
          Positioned(
            top: 0,
            left: 0,
            right: 0,
            height: h * .42,
            child: DecoratedBox(
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  begin: Alignment.topCenter,
                  end: Alignment.bottomCenter,
                  colors: [
                    sky.withAlpha(210),
                    sky.withAlpha(95),
                    sky.withAlpha(0),
                  ],
                  stops: const [0, .45, 1],
                ),
              ),
            ),
          ),
        ],
      ),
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

// Perkiraan ukuran bulatan navbar saat menciut + jarak dari bawah.
// Sesuaikan bila mini player terlihat tidak sejajar dengan bulatan.
const double _kBarCircle = 64;
const double _kBarBottom = 12;

class _ShellState extends State<Shell> {
  int _tab = 0;
  final List<LibItem> _items = [];
  LibItem? _toast;
  int _toastSeq = 0;
  final _toastBox = GlobalKey();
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
    _Bk.load();
    _Meta.ensureLoaded();
    _hub.library = _items;
    _hub.onReplaced = _replaced;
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
    );
    _search = SearchPage(onOpenTool: _openTool);
    _lib = LibraryPage(items: _items, onOpen: _open, onRefresh: _scan);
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

  void _open(LibItem it, Rect anchor) => openItemSheet(
        context,
        it,
        anchor,
        onReplaced: _replaced,
        onSaved: _saved,
      );

  /// Item diedit / dikembalikan: ganti di daftar (tanpa duplikat).
  void _replaced(LibItem old, LibItem neu) {
    final i = _items.indexWhere((x) => x.uri == old.uri && x.name == old.name);
    _Meta.copy(old.key, neu.key);
    final cur = _hub.item;
    if (cur != null && cur.uri == old.uri && cur.name == old.name) {
      _hub.playItem(neu); // pemutar memuat versi baru
    }
    setState(() {
      if (i >= 0) {
        _items[i] = neu;
      } else {
        _items.insert(0, neu);
      }
      _buildPages();
    });
    _Store.save(_items);
  }

  /// Membaca isi folder Download/Toolpack (termasuk unduhan versi lama).
  bool _permAsked = false;

  Future<void> _scan() async {
    try {
      // Izin baca media: tanpa ini Android menyembunyikan unduhan dari versi
      // aplikasi lama (tanda tangan APK berbeda / sudah dipasang ulang).
      if (!_permAsked) {
        _permAsked = true;
        try {
          await _native.invokeMethod<bool>('perm');
        } catch (_) {}
      }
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
      unawaited(_recoverMeta(List<LibItem>.of(all)));
    } catch (_) {}
  }

  /// Item tanpa catatan meta (mis. setelah pasang ulang): baca judul, artis
  /// dan cover dari tag di dalam filenya.
  Future<void> _recoverMeta(List<LibItem> list) async {
    await _Meta.ensureLoaded();
    var n = 0;
    for (final it in list) {
      if (!mounted) return;
      if (await _Meta.recover(it)) {
        n++;
        if (n % 4 == 0 && mounted) setState(_buildPages);
      }
    }
    if (n > 0 && mounted) setState(_buildPages);
  }

  void _openTool(String id) {
    setState(() => _tab = 0);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _homeKey.currentState?.openTool(id);
    });
  }

  @override
  Widget build(BuildContext context) {
    final pages = <Widget>[_home, _search, _lib, _me];
    final top = MediaQuery.paddingOf(context).top;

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
                  : Container(
                      key: _toastBox,
                      child: TpToast(
                        key: ValueKey(_toastSeq),
                        item: _toast!,
                        onTap: () {
                          final it = _toast!;
                          final ctx = _toastBox.currentContext;
                          final r = ctx != null
                              ? _rectOf(ctx)
                              : Rect.fromLTWH(14, top + 10, 300, 70);
                          setState(() => _toast = null);
                          _open(it, r);
                        },
                        onDone: () {
                          if (mounted) setState(() => _toast = null);
                        },
                      ),
                    ),
            ),
            // Pemutar mini: kecil, melayang di atas navbar, tidak menutupi layar.
            // Navbar menciut jadi bulatan -> pemutar mini pindah ke sebelahnya.
            ListenableBuilder(
              listenable: _minimize,
              builder: (ctx, _) {
                final m = _minimize.minimized;
                final pad = MediaQuery.paddingOf(ctx).bottom;
                return AnimatedPositioned(
                  duration: const Duration(milliseconds: 380),
                  curve: Curves.easeOutCubic,
                  left: m ? 14 + _kBarCircle + 10 : 14,
                  right: 14,
                  bottom: m ? pad + _kBarBottom : pad + 100,
                  child: const TpMiniPlayer(),
                );
              },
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
      MediaQuery.paddingOf(context).top + 28,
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

  /// Sisi lurus: abu-abu agak terang. Lengkungan: bertransisi ke hitam,
  /// paling gelap tepat di tengah lengkungan (ujung kiri dan kanan).
  @override
  void paint(Canvas canvas, Size size) {
    if (size.width <= 0 || size.height <= 0) return;
    final s = _cl(strength, 0, 1);
    final rect = Offset.zero & size;
    final rr =
        RRect.fromRectAndRadius(rect.deflate(.75), Radius.circular(radius));
    final r = math.min(radius, math.min(size.width, size.height) / 2);
    final f = _cl(r / size.width, 0.02, 0.5);
    final gray = Color.fromRGBO(214, 216, 222, .48 + .25 * s);
    const dark = Color.fromRGBO(0, 0, 0, .92);
    final paint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.6
      ..shader = LinearGradient(
        begin: Alignment.centerLeft,
        end: Alignment.centerRight,
        colors: [dark, gray, gray, dark],
        stops: [0, f, 1 - f, 1],
      ).createShader(rect);
    canvas.drawRRect(rr, paint);
  }

  @override
  bool shouldRepaint(_EdgePainter old) =>
      old.radius != radius || old.strength != strength;
}

/// Permukaan kaca. backdrop = true menambah blur latar (mahal; hanya untuk
/// permukaan yang benar-benar menutupi konten, mis. notifikasi).
class TpGlass extends StatelessWidget {
  const TpGlass({
    super.key,
    required this.child,
    this.radius = 28,
    this.blur = 18,
    this.strength = 0,
    this.glow = 0,
    this.backdrop = false,
    this.padding = EdgeInsets.zero,
  });
  final Widget child;
  final double radius;
  final double blur;
  final double strength;
  final double glow;
  final bool backdrop;
  final EdgeInsetsGeometry padding;

  @override
  Widget build(BuildContext context) {
    final st = _cl(strength, 0, 1);
    final gl = _cl(glow, 0, 1);
    Widget body = CustomPaint(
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
    );
    if (backdrop) {
      body = BackdropFilter(
        filter: ImageFilter.blur(sigmaX: blur, sigmaY: blur),
        child: body,
      );
    }
    return DecoratedBox(
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(radius),
        boxShadow: [BoxShadow(color: _w(.15 * gl), blurRadius: 26)],
      ),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(radius),
        child: body,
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
    this.onLongPress,
    this.scale = .96,
  });
  final Widget child;
  final VoidCallback? onTap;
  final VoidCallback? onLongPress;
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
      onLongPress: widget.onLongPress,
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
                  child: Builder(
                    builder: (_) => CustomPaint(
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
  final ValueNotifier<double> _t = ValueNotifier<double>(0);
  late final Ticker _tick;
  int _last = 0;

  @override
  void initState() {
    super.initState();
    // ~30 fps sudah cukup untuk api dan jauh lebih hemat GPU daripada 60 fps.
    _tick = createTicker((d) {
      final ms = d.inMilliseconds;
      if (ms - _last >= 33) {
        _last = ms;
        _t.value = (ms % 1800) / 1800.0;
      }
    })
      ..start();
  }

  @override
  void dispose() {
    _tick.dispose();
    _t.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: widget.size,
      height: widget.size * 1.15,
      child: RepaintBoundary(
        child: CustomPaint(painter: _FlamePainter(_t)),
      ),
    );
  }
}

class _FlamePainter extends CustomPainter {
  _FlamePainter(this.c) : super(repaint: c);
  final ValueNotifier<double> c;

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

    // Cahaya lembut: gradasi radial (tanpa MaskFilter blur yang mahal).
    final center = Offset(w / 2, h * .70);
    final glow = kMonoFlame
        ? const Color.fromRGBO(255, 255, 255, .18)
        : const Color.fromRGBO(255, 120, 20, .24);
    canvas.drawCircle(
      center,
      w * .55,
      Paint()
        ..shader = RadialGradient(colors: [glow, glow.withAlpha(0)])
            .createShader(Rect.fromCircle(center: center, radius: w * .55)),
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
            backdrop: true,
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
// Menu samping (popover) + pemutar mini
//
// Pengganti GlassDialog (pop-up kaca layar penuh yang berat). Menu muncul DI
// SAMPING item yang ditekan / ditahan, ukurannya hanya sebesar isinya, dan
// tampilannya memakai LiquidGlassLite dari paket liquid_glass_easy (tanpa
// shader, tanpa capture layar: hanya satu blur kecil), jadi tetap ringan.
//
// Aturan posisi:
//   Horizontal : utamakan di KANAN item. Kalau kanan tidak muat, di KIRI.
//                Kalau dua-duanya tidak muat (item selebar layar), tepat di
//                bawah / atas item.
//   Vertikal   : utamakan memanjang ke BAWAH (sisi atas menu sejajar atas item).
//                Kalau bawah tidak muat, memanjang ke ATAS. Kalau dua-duanya
//                tidak muat, pilih sisi yang lebih lega.
// ===========================================================================

/// Permukaan kaca untuk menu dan pemutar mini (liquid_glass_easy, mode lite).
class _TpGlassBox extends StatelessWidget {
  const _TpGlassBox({required this.child, this.radius = 26, this.blur = 6});
  final Widget child;
  final double radius;
  final double blur;

  @override
  Widget build(BuildContext context) {
    final br = BorderRadius.circular(radius);
    return DecoratedBox(
      decoration: BoxDecoration(
        borderRadius: br,
        boxShadow: const [
          BoxShadow(
            color: Color(0x59000000),
            blurRadius: 30,
            offset: Offset(0, 12),
          ),
        ],
      ),
      child: ClipRRect(
        borderRadius: br,
        child: Stack(
          children: [
            Positioned.fill(
              child: lge.LiquidGlassLite(
                shape: lge.LiquidGlassShape(cornerRadius: radius),
                specular: const lge.LiquidGlassLight.specular(thickness: 6),
                glow: const lge.LiquidGlassLight.glow(intensity: .7),
                blur: blur,
                color: const Color(0xB3101114),
                child: const SizedBox.expand(),
              ),
            ),
            child,
          ],
        ),
      ),
    );
  }
}

Rect _rectOf(BuildContext c) {
  final b = c.findRenderObject();
  if (b is! RenderBox || !b.hasSize) return Rect.zero;
  return b.localToGlobal(Offset.zero) & b.size;
}

// ---- isi menu ---------------------------------------------------------------

abstract class TpNode {
  const TpNode();
}

/// Satu baris menu. goto = buka halaman lain di menu yang sama.
class TpItem extends TpNode {
  const TpItem({
    required this.title,
    this.sub,
    this.icon,
    this.checked = false,
    this.onTap,
    this.goto,
    this.close = false,
  });
  final String title;
  final String? sub;
  final IconData? icon;
  final bool checked;
  final VoidCallback? onTap;
  final String? goto;
  final bool close; // tutup menu setelah diketuk
}

class TpHeader extends TpNode {
  const TpHeader(this.title, {this.sub, this.icon});
  final String title;
  final String? sub;
  final IconData? icon;
}

class TpNote extends TpNode {
  const TpNote(this.text);
  final String text;
}

class TpDivider extends TpNode {
  const TpDivider();
}

/// Slider liquid glass di dalam menu. value dinormalkan 0..1.
class TpSlide extends TpNode {
  const TpSlide({
    required this.label,
    required this.valueText,
    required this.value,
    required this.onChanged,
  });
  final String label;
  final String valueText;
  final double value;
  final ValueChanged<double> onChanged;
}

class TpPage {
  const TpPage(this.title, this.nodes);
  final String title;
  final List<TpNode> nodes;
}

typedef TpPages = Map<String, TpPage> Function();

final ValueNotifier<int> _idleTick = ValueNotifier<int>(0);

/// Membuka menu di samping [anchor] (rect item dalam koordinat layar).
Future<void> showTpMenu(
  BuildContext context, {
  required Rect anchor,
  required TpPages pages,
  Listenable? listenable,
  double width = 272,
}) {
  HapticFeedback.selectionClick();
  return Navigator.of(context, rootNavigator: true).push<void>(
    _TpMenuRoute(
      anchor: anchor,
      pages: pages,
      listenable: listenable ?? _idleTick,
      width: width,
    ),
  );
}

class _TpMenuRoute extends PopupRoute<void> {
  _TpMenuRoute({
    required this.anchor,
    required this.pages,
    required this.listenable,
    required this.width,
  });
  final Rect anchor;
  final TpPages pages;
  final Listenable listenable;
  final double width;

  @override
  Color? get barrierColor => const Color(0x1F000000);

  @override
  bool get barrierDismissible => true;

  @override
  String? get barrierLabel => 'Tutup menu';

  @override
  Duration get transitionDuration => const Duration(milliseconds: 220);

  @override
  Duration get reverseTransitionDuration => const Duration(milliseconds: 150);

  @override
  Widget buildPage(
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
  ) {
    return _TpMenuHost(
      anchor: anchor,
      pages: pages,
      listenable: listenable,
      width: width,
      animation: animation,
    );
  }
}

/// Ingatan posisi: arah ditentukan sekali (saat pertama tampil), supaya menu
/// tidak melompat ke sisi lain ketika pindah halaman dan ukurannya berubah.
class _Place {
  int side = 99; // 1 kanan, -1 kiri, 0 bawah/atas item
  bool? down; // true = memanjang ke bawah
}

class _MenuPlacer extends SingleChildLayoutDelegate {
  _MenuPlacer(this.anchor, this.safe, this.memo);
  final Rect anchor;
  final EdgeInsets safe;
  final _Place memo;

  static const double _m = 12; // jarak minimum dari tepi layar
  static const double _gap = 10; // jarak menu dari item

  @override
  BoxConstraints getConstraintsForChild(BoxConstraints c) => BoxConstraints(
        maxWidth: math.max(0, c.maxWidth - 2 * _m),
        maxHeight: math.max(120, c.maxHeight - safe.top - safe.bottom - 2 * _m),
      );

  @override
  Offset getPositionForChild(Size size, Size child) {
    final w = child.width;
    final h = child.height;
    final top = safe.top + _m;
    final bottom = size.height - safe.bottom - _m;

    if (memo.side == 99) {
      if (anchor.right + _gap + w <= size.width - _m) {
        memo.side = 1;
      } else if (anchor.left - _gap - w >= _m) {
        memo.side = -1;
      } else {
        memo.side = 0;
      }
    }
    final side = memo.side;

    if (memo.down == null) {
      final fromTop = side == 0 ? anchor.bottom + _gap : anchor.top;
      final fromBottom = side == 0 ? anchor.top - _gap : anchor.bottom;
      if (fromTop + h <= bottom) {
        memo.down = true;
      } else if (fromBottom - h >= top) {
        memo.down = false;
      } else {
        memo.down = (bottom - fromTop) >= (fromBottom - top);
      }
    }
    final down = memo.down ?? true;

    final x = side == 1
        ? anchor.right + _gap
        : (side == -1 ? anchor.left - _gap - w : anchor.center.dx - w / 2);
    final y = side == 0
        ? (down ? anchor.bottom + _gap : anchor.top - _gap - h)
        : (down ? anchor.top : anchor.bottom - h);

    return Offset(
      _cl(x, _m, math.max(_m, size.width - _m - w)),
      _cl(y, top, math.max(top, bottom - h)),
    );
  }

  @override
  bool shouldRelayout(_MenuPlacer old) =>
      old.anchor != anchor || old.safe != safe;
}

class _TpMenuHost extends StatefulWidget {
  const _TpMenuHost({
    required this.anchor,
    required this.pages,
    required this.listenable,
    required this.width,
    required this.animation,
  });
  final Rect anchor;
  final TpPages pages;
  final Listenable listenable;
  final double width;
  final Animation<double> animation;

  @override
  State<_TpMenuHost> createState() => _TpMenuHostState();
}

class _TpMenuHostState extends State<_TpMenuHost> {
  final _stack = <String>['root'];
  final _memo = _Place();
  int _dir = 1;

  void _go(String id) => setState(() {
        _dir = 1;
        _stack.add(id);
      });

  void _back() {
    if (_stack.length > 1) {
      setState(() {
        _dir = -1;
        _stack.removeLast();
      });
    }
  }

  void _tap(TpItem it) {
    HapticFeedback.selectionClick();
    if (it.goto != null) {
      _go(it.goto!);
      return;
    }
    it.onTap?.call();
    if (it.close && mounted) Navigator.of(context).pop();
  }

  Widget _node(TpNode n) {
    if (n is TpItem) return _TpRow(item: n, onTap: () => _tap(n));
    if (n is TpHeader) {
      return Padding(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 6),
        child: Row(
          children: [
            if (n.icon != null)
              Container(
                width: 38,
                height: 38,
                margin: const EdgeInsets.only(right: 12),
                decoration: BoxDecoration(
                  color: _w(.12),
                  borderRadius: BorderRadius.circular(13),
                ),
                child: Icon(n.icon, size: 20),
              ),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    n.title,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      fontSize: 14.5,
                      fontWeight: FontWeight.w700,
                      height: 1.25,
                    ),
                  ),
                  if (n.sub != null)
                    Text(
                      n.sub!,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(color: _muted, fontSize: 12),
                    ),
                ],
              ),
            ),
          ],
        ),
      );
    }
    if (n is TpNote) {
      return Padding(
        padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
        child: Text(
          n.text,
          style: const TextStyle(color: _muted, fontSize: 12.5, height: 1.3),
        ),
      );
    }
    if (n is TpDivider) {
      return Container(
        height: 1,
        margin: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
        color: _w(.10),
      );
    }
    if (n is TpSlide) {
      return Padding(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 6),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(
                    n.label,
                    style: const TextStyle(
                      fontSize: 15.5,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
                Text(
                  n.valueText,
                  style: const TextStyle(color: _muted, fontSize: 14),
                ),
              ],
            ),
            const SizedBox(height: 6),
            Center(
              child: lge.LiquidGlassSlider(
                value: _cl(n.value, 0, 1),
                onChanged: n.onChanged,
                width: widget.width - 44,
              ),
            ),
          ],
        ),
      );
    }
    return const SizedBox.shrink();
  }

  Widget _panel(double maxH) {
    final pages = widget.pages();
    final id = _stack.last;
    final page = pages[id] ?? pages['root'] ?? const TpPage('', []);
    final sub = _stack.length > 1;

    final column = Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (sub) ...[
          GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: _back,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(10, 4, 16, 4),
              child: Row(
                children: [
                  const Icon(Icons.chevron_left_rounded, size: 28),
                  const SizedBox(width: 2),
                  Expanded(
                    child: Text(
                      page.title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        fontSize: 16,
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
          _node(const TpDivider()),
        ],
        for (final n in page.nodes) _node(n),
      ],
    );

    return RepaintBoundary(
      child: SizedBox(
        width: widget.width,
        child: _TpGlassBox(
          child: AnimatedSize(
            duration: const Duration(milliseconds: 220),
            curve: Curves.easeOutCubic,
            alignment: Alignment.topCenter,
            child: ConstrainedBox(
              constraints: BoxConstraints(maxHeight: maxH),
              child: SingleChildScrollView(
                padding: const EdgeInsets.symmetric(vertical: 8),
                child: TweenAnimationBuilder<double>(
                  key: ValueKey(id),
                  tween: Tween<double>(begin: 0, end: 1),
                  duration: const Duration(milliseconds: 200),
                  curve: Curves.easeOutCubic,
                  builder: (context, v, child) => Opacity(
                    opacity: _cl(v, 0, 1),
                    child: Transform.translate(
                      offset: Offset(14 * _dir * (1 - v), 0),
                      child: child,
                    ),
                  ),
                  child: column,
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Alignment _origin() {
    final x = _memo.side == 1 ? -1.0 : (_memo.side == -1 ? 1.0 : 0.0);
    final y = (_memo.down ?? true) ? -1.0 : 1.0;
    return Alignment(x, y);
  }

  @override
  Widget build(BuildContext context) {
    final size = MediaQuery.sizeOf(context);
    final safe = MediaQuery.paddingOf(context);
    final maxH = size.height - safe.top - safe.bottom - 24;

    return PopScope(
      canPop: _stack.length == 1,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) _back();
      },
      child: CustomSingleChildLayout(
        delegate: _MenuPlacer(widget.anchor, safe, _memo),
        child: AnimatedBuilder(
          animation: widget.animation,
          builder: (context, child) {
            final t = Curves.easeOutCubic.transform(
              _cl(widget.animation.value, 0, 1),
            );
            return Opacity(
              opacity: t,
              child: Transform.scale(
                scale: .9 + .1 * t,
                alignment: _origin(),
                child: child,
              ),
            );
          },
          child: AnimatedBuilder(
            animation: widget.listenable,
            builder: (context, _) => _panel(maxH),
          ),
        ),
      ),
    );
  }
}

class _TpRow extends StatefulWidget {
  const _TpRow({required this.item, required this.onTap});
  final TpItem item;
  final VoidCallback onTap;

  @override
  State<_TpRow> createState() => _TpRowState();
}

class _TpRowState extends State<_TpRow> {
  bool _down = false;

  void _set(bool v) {
    if (_down != v) setState(() => _down = v);
  }

  @override
  Widget build(BuildContext context) {
    final it = widget.item;
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTapDown: (_) => _set(true),
      onTapUp: (_) => _set(false),
      onTapCancel: () => _set(false),
      onTap: widget.onTap,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 90),
        margin: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 10),
        decoration: BoxDecoration(
          color: _down ? _w(.12) : Colors.transparent,
          borderRadius: BorderRadius.circular(18),
        ),
        child: Row(
          children: [
            if (it.icon != null) ...[
              Icon(it.icon, size: 22),
              const SizedBox(width: 12),
            ],
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    it.title,
                    style: const TextStyle(
                      fontSize: 16.5,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  if (it.sub != null)
                    Text(
                      it.sub!,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(color: _muted, fontSize: 12.5),
                    ),
                ],
              ),
            ),
            if (it.checked)
              const Icon(Icons.check_rounded, size: 22)
            else if (it.goto != null)
              const Icon(Icons.chevron_right_rounded, size: 22, color: _muted),
          ],
        ),
      ),
    );
  }
}

/// Ketuk ATAU tahan item: buka menu di sampingnya. Untuk item selebar layar
/// (tidak ada ruang di samping), menu dipasang di samping posisi jari.
class TpItemTap extends StatefulWidget {
  const TpItemTap({super.key, required this.child, required this.onMenu});
  final Widget child;
  final void Function(Rect anchor) onMenu;

  @override
  State<TpItemTap> createState() => _TpItemTapState();
}

class _TpItemTapState extends State<TpItemTap> {
  Offset _pos = Offset.zero;

  Rect _anchor() {
    final r = _rectOf(context);
    final sw = MediaQuery.sizeOf(context).width;
    if (r.width > sw - 300) {
      return Rect.fromLTWH(_pos.dx - 6, r.top, 12, r.height);
    }
    return r;
  }

  @override
  Widget build(BuildContext context) {
    return Listener(
      onPointerDown: (e) => _pos = e.position,
      child: TpPressable(
        onTap: () => widget.onMenu(_anchor()),
        onLongPress: () {
          HapticFeedback.mediumImpact();
          widget.onMenu(_anchor());
        },
        child: widget.child,
      ),
    );
  }
}

// ===========================================================================
// Pemutar mini: tidak menutupi layar, melayang di atas navbar
// ===========================================================================

final GlobalKey<NavigatorState> _navKey = GlobalKey<NavigatorState>();

// ===========================================================================
// Metadata item Pustaka: foto profil pembuat (jadi cover), nama, judul.
// Disimpan di meta.json, kunci "folder/nama-file", jadi tetap ada walau daftar
// Pustaka dipindai ulang.
// ===========================================================================

class _Meta {
  static final Map<String, Map<String, String>> _m = {};

  static Future<File> _file() async => File(
      '${(await getApplicationSupportDirectory()).path}/meta.json');

  static Future<Directory> coverDir() async {
    final d =
        Directory('${(await getApplicationSupportDirectory()).path}/covers');
    if (!await d.exists()) await d.create(recursive: true);
    return d;
  }

  static Future<void>? _ready;
  static Future<void> ensureLoaded() => _ready ??= load();
  static final Set<String> _tried = {};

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

  static Map<String, String>? of(String key) => _m[key];

  static Future<void> put(
    String key, {
    String cover = '',
    String author = '',
    String title = '',
  }) async {
    _m[key] = {'cover': cover, 'author': author, 'title': title};
    await _save();
  }

  /// Setelah aplikasi dipasang ulang catatan meta.json hilang, tapi judul,
  /// artis dan cover ikut tertanam di dalam file: baca lagi dari file itu.
  /// true bila ada yang berhasil dipulihkan.
  static Future<bool> recover(LibItem it) async {
    if (it.kind == 'image' || _m.containsKey(it.key)) return false;
    if (!_tried.add(it.key)) return false;
    final n = it.name.toLowerCase();
    final isAudio = n.endsWith('.mp3') || n.endsWith('.m4a');
    if (!isAudio && !n.endsWith('.mp4')) return false;
    if (it.path.isEmpty || !File(it.path).existsSync()) return false;
    var title = '';
    var author = '';
    var cover = '';
    try {
      final tmp = await getTemporaryDirectory();
      final stamp = DateTime.now().microsecondsSinceEpoch;
      final txt = '${tmp.path}/meta-$stamp.txt';
      await _ffmpegRun(['-y', '-i', it.path, '-f', 'ffmetadata', txt]);
      String unesc(String v) =>
          v.replaceAllMapped(RegExp(r'\\(.)'), (m) => m.group(1) ?? '');
      for (final line in await File(txt).readAsLines()) {
        if (line.startsWith('[')) break; // hanya metadata global
        final i = line.indexOf('=');
        if (i <= 0) continue;
        final k = line.substring(0, i).toLowerCase();
        final v = unesc(line.substring(i + 1)).trim();
        if (k == 'title') title = v;
        if (k == 'artist') author = v;
      }
      try {
        await File(txt).delete();
      } catch (_) {}
      {
        final dir = await coverDir();
        final dst = '${dir.path}/${_safe('${it.folder}-${it.name}')}.jpg';
        try {
          // audio: cover = gambar pertama; video: gambar kedua (setelah videonya)
          await _ffmpegRun([
            '-y',
            '-i',
            it.path,
            '-map',
            isAudio ? '0:v:0' : '0:v:1',
            '-an',
            '-frames:v',
            '1',
            dst,
          ]);
          if (File(dst).existsSync() && File(dst).lengthSync() > 0) {
            cover = dst;
          }
        } catch (_) {}
      }
    } catch (_) {}
    // Tanpa tag pun dicatat (kosong) supaya tidak dibaca berulang kali.
    _m[it.key] = {'cover': cover, 'author': author, 'title': title};
    await _save();
    return title.isNotEmpty || author.isNotEmpty || cover.isNotEmpty;
  }

  static Future<void> copy(String from, String to) async {
    if (from == to) return;
    final v = _m[from];
    if (v == null) return;
    _m[to] = Map<String, String>.from(v);
    await _save();
  }
}

/// Unduh foto profil pembuat (cadangan: thumbnail) untuk dijadikan cover.
Future<File?> _fetchCover(MediaInfo info) async {
  final url = info.avatar.isNotEmpty ? info.avatar : info.cover;
  if (url.isEmpty) return null;
  try {
    return await _httpFetch(
      url,
      'cov-${DateTime.now().microsecondsSinceEpoch}.jpg',
      (_) {},
    );
  } catch (_) {
    return null;
  }
}

/// Tulis judul, artis dan cover ke DALAM file (ID3 untuk mp3, tag MP4 untuk
/// m4a/mp4), jadi tetap ada walau aplikasi dipasang ulang atau file dipindah.
/// Bila gagal / format lain, file dikembalikan apa adanya.
Future<File> _embedTags(
  File f, {
  String title = '',
  String artist = '',
  String coverPath = '',
}) async {
  final n = f.path.toLowerCase();
  final isMp3 = n.endsWith('.mp3');
  final isVideo = n.endsWith('.mp4');
  if (!isMp3 && !isVideo && !n.endsWith('.m4a')) return f;
  if (title.isEmpty && artist.isEmpty && coverPath.isEmpty) return f;
  try {
    final tmp = await getTemporaryDirectory();
    final stamp = DateTime.now().microsecondsSinceEpoch;
    String? cover;
    if (coverPath.isNotEmpty && await File(coverPath).exists()) {
      final c = '${tmp.path}/tagcov-$stamp.jpg';
      try {
        // pastikan benar-benar JPEG (sumbernya bisa webp) dan tidak terlalu besar
        await _ffmpegRun([
          '-y',
          '-i',
          coverPath,
          '-frames:v',
          '1',
          '-vf',
          'scale=600:-2',
          '-q:v',
          '3',
          c,
        ]);
        cover = c;
      } catch (_) {}
    }
    final ext = isMp3 ? 'mp3' : (isVideo ? 'mp4' : 'm4a');
    final out = '${tmp.path}/tag-$stamp.$ext';
    final args = <String>['-y', '-i', f.path];
    if (cover != null) args.addAll(['-i', cover]);
    if (isVideo) {
      args.addAll(['-map', '0:v:0', '-map', '0:a?']);
    } else {
      args.addAll(['-map', '0:a']);
    }
    if (cover != null) args.addAll(['-map', '1:v']);
    args.addAll(['-c', 'copy']);
    if (cover != null) {
      // cover = trek video ke-2 (video) / ke-1 (audio), ditandai attached_pic
      args.addAll(['-disposition:v:${isVideo ? 1 : 0}', 'attached_pic']);
    }
    if (isMp3) {
      args.addAll(['-id3v2_version', '3']);
      if (cover != null) {
        args.addAll([
          '-metadata:s:v',
          'title=Album cover',
          '-metadata:s:v',
          'comment=Cover (front)',
        ]);
      }
    }
    if (title.isNotEmpty) args.addAll(['-metadata', 'title=$title']);
    if (artist.isNotEmpty) args.addAll(['-metadata', 'artist=$artist']);
    args.add(out);
    await _ffmpegRun(args);
    if (await File(out).length() > 0) return File(out);
  } catch (_) {}
  return f;
}

/// Simpan foto profil pembuat + nama + judul untuk item (di meta.json, sebagai
/// cadangan cepat; salinan utamanya ada di dalam file).
Future<void> _saveMeta(LibItem item, MediaInfo info, {File? cover}) async {
  String path = '';
  final f = cover ?? await _fetchCover(info);
  if (f != null) {
    try {
      final dir = await _Meta.coverDir();
      final dst =
          File('${dir.path}/${_safe('${item.folder}-${item.name}')}.jpg');
      await f.copy(dst.path);
      path = dst.path;
    } catch (_) {}
  }
  await _Meta.put(
    item.key,
    cover: path,
    author: info.author,
    title: info.track.isNotEmpty ? info.track : info.title,
  );
}

final Map<String, Color> _tintCache = {};

/// Warna dominan cover (piksel berwarna lebih berpengaruh daripada yang
/// abu-abu), digelapkan secukupnya: dipakai sebagai gradasi bawah pemutar.
Future<Color> _tintOf(String path) async {
  final hit = _tintCache[path];
  if (hit != null) return hit;
  var out = const Color(0xFF2A1F1A);
  try {
    final bytes = await File(path).readAsBytes();
    final codec =
        await ui.instantiateImageCodec(bytes, targetWidth: 32, targetHeight: 32);
    final fr = await codec.getNextFrame();
    final bd = await fr.image.toByteData(format: ui.ImageByteFormat.rawRgba);
    if (bd != null) {
      double r = 0, g = 0, b = 0, wsum = 0;
      final n = bd.lengthInBytes ~/ 4;
      for (var i = 0; i < n; i++) {
        final pr = bd.getUint8(i * 4).toDouble();
        final pg = bd.getUint8(i * 4 + 1).toDouble();
        final pb = bd.getUint8(i * 4 + 2).toDouble();
        final mx = math.max(pr, math.max(pg, pb));
        final mn = math.min(pr, math.min(pg, pb));
        final sat = mx <= 0 ? 0.0 : (mx - mn) / mx;
        final lum = mx / 255.0;
        // abaikan piksel yang nyaris hitam; utamakan yang berwarna
        final w = (.08 + sat * sat * 3) * (lum < .12 ? .15 : 1);
        r += pr * w;
        g += pg * w;
        b += pb * w;
        wsum += w;
      }
      if (wsum > 0) {
        final hsl = HSLColor.fromColor(Color.fromARGB(
            255, (r / wsum).round(), (g / wsum).round(), (b / wsum).round()));
        out = hsl
            .withLightness(_cl(hsl.lightness * .55, .17, .30))
            .withSaturation(_cl(hsl.saturation, .12, .62))
            .toColor();
      }
    }
  } catch (_) {}
  _tintCache[path] = out;
  return out;
}

/// Video tanpa cover: ambil satu gambar kecil dari videonya lalu hitung
/// warnanya.
Future<Color> _tintOfVideo(LibItem it) async {
  final k = 'video:${it.key}';
  final hit = _tintCache[k];
  if (hit != null) return hit;
  var out = const Color(0xFF2A1F1A);
  try {
    final src = await _resolveItemFile(it);
    final tmp = await getTemporaryDirectory();
    final jpg = '${tmp.path}/tint-${it.key.hashCode.abs()}.jpg';
    await _ffmpegRun([
      '-y',
      '-ss',
      '1',
      '-i',
      src.path,
      '-frames:v',
      '1',
      '-vf',
      'scale=64:-2',
      jpg,
    ]);
    out = await _tintOf(jpg);
  } catch (_) {}
  _tintCache[k] = out;
  return out;
}

// ===========================================================================
// Teks berjalan: judul kepanjangan bergerak ke kiri, sisi kiri & kanan memudar
// ===========================================================================

class TpMarquee extends StatefulWidget {
  const TpMarquee(this.text, {super.key, this.style, this.fade = 16});
  final String text;
  final TextStyle? style;
  final double fade;

  @override
  State<TpMarquee> createState() => _TpMarqueeState();
}

class _TpMarqueeState extends State<TpMarquee>
    with SingleTickerProviderStateMixin {
  late final AnimationController _c = AnimationController(vsync: this);
  String _sig = '';

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final style = widget.style ?? DefaultTextStyle.of(context).style;
    return LayoutBuilder(
      builder: (context, cons) {
        final tp = TextPainter(
          text: TextSpan(text: widget.text, style: style),
          textDirection: TextDirection.ltr,
          maxLines: 1,
        )..layout();
        final boxW = cons.maxWidth;
        final h = tp.height;
        if (tp.width <= boxW || !boxW.isFinite) {
          if (_c.isAnimating) _c.stop();
          _sig = '';
          return SizedBox(
            height: h,
            child: Text(widget.text,
                style: style, maxLines: 1, softWrap: false),
          );
        }
        const gap = 44.0;
        final dist = tp.width + gap;
        const pauseMs = 1400;
        final moveMs = (dist / 42 * 1000).round();
        final sig = '${widget.text}|${boxW.round()}';
        if (sig != _sig) {
          _sig = sig;
          _c.duration = Duration(milliseconds: pauseMs + moveMs);
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (mounted && _sig == sig) _c.repeat();
          });
        }
        final pauseFrac = pauseMs / (pauseMs + moveMs);
        final f = _cl(widget.fade / boxW, 0.02, .3);
        return SizedBox(
          height: h,
          child: ClipRect(
            child: ShaderMask(
              blendMode: BlendMode.dstIn,
              shaderCallback: (r) => LinearGradient(
                colors: const [
                  Color(0x00000000),
                  Color(0xFF000000),
                  Color(0xFF000000),
                  Color(0x00000000),
                ],
                stops: [0, f, 1 - f, 1],
              ).createShader(r),
              child: AnimatedBuilder(
                animation: _c,
                builder: (context, _) {
                  final t = _c.value;
                  final off = t < pauseFrac
                      ? 0.0
                      : (t - pauseFrac) / (1 - pauseFrac) * dist;
                  return OverflowBox(
                    alignment: Alignment.centerLeft,
                    minWidth: 0,
                    maxWidth: double.infinity,
                    child: Transform.translate(
                      offset: Offset(-off + (off == 0 ? widget.fade * .5 : 0), 0),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Text(widget.text,
                              style: style, maxLines: 1, softWrap: false),
                          const SizedBox(width: gap),
                          Text(widget.text,
                              style: style, maxLines: 1, softWrap: false),
                        ],
                      ),
                    ),
                  );
                },
              ),
            ),
          ),
        );
      },
    );
  }
}

// ===========================================================================
// Hub pemutar (satu pemutar untuk seluruh aplikasi)
// ===========================================================================

// ===========================================================================
// Mesin pemutar: audio memakai just_audio (efek real-time lewat mesin audio
// Android), video tetap memakai video_player.
// ===========================================================================

// ===========================================================================
// Mode aman: bila aplikasi crash tepat saat mencoba fitur berisiko (efek audio
// bawaan Android / layanan notifikasi), fitur itu dimatikan otomatis pada
// pembukaan berikutnya. Penanda ditulis sebelum mencoba dan dihapus bila
// aman (beberapa detik kemudian, atau saat aplikasi ke latar secara normal).
// ===========================================================================

/// Efek bawaan Android (equalizer / pengeras suara) tidak andal di sebagian HP
/// (bisa crash atau diam-diam tidak berbunyi). Bass, volume di atas 100% dan
/// Lo-fi karena itu selalu dirender lewat FFmpeg, yang terbukti bekerja.
const bool _kNativeFx = false;
bool _noFx = false;
bool _noNotif = false;
String _safeNote = '';
String _diagEngine = '-';
String _diagNotif = '-';
String _diagErr = '';

String _diagText() =>
    'Mesin: $_diagEngine • bass/volume: ${(_kNativeFx && !_noFx) ? 'bawaan Android' : 'render'} • notifikasi: $_diagNotif'
    '${_diagErr.isEmpty ? '' : '\n$_diagErr'}';

Future<File> _flagFile(String n) async =>
    File('${(await getApplicationSupportDirectory()).path}/$n');

Future<void> _armTry(String n) async {
  try {
    await (await _flagFile(n)).writeAsString('1');
  } catch (_) {}
}

Future<void> _disarmTry(String n) async {
  try {
    final f = await _flagFile(n);
    if (await f.exists()) await f.delete();
  } catch (_) {}
}

Future<void> _initSafety() async {
  try {
    // versi lama menandai terlalu luas: sekali saja, hapus tanda lama
    final v2 = await _flagFile('safety_v2');
    if (!await v2.exists()) {
      await _disarmTry('no_fx');
      await _disarmTry('no_notif');
      await _disarmTry('try_fx');
      await _disarmTry('try_notif');
      await v2.writeAsString('1');
    }
    final tf = await _flagFile('try_fx');
    final tn = await _flagFile('try_notif');
    final hadFx = await tf.exists();
    final hadNotif = await tn.exists();
    // Bila keduanya sedang dicoba saat crash, penyebabnya belum jelas: matikan
    // efek dulu saja (paling dicurigai); notifikasi dicoba lagi.
    if (hadFx) await (await _flagFile('no_fx')).writeAsString('1');
    if (hadNotif && !hadFx) {
      await (await _flagFile('no_notif')).writeAsString('1');
    }
    await _disarmTry('try_fx');
    await _disarmTry('try_notif');
    _noFx = await (await _flagFile('no_fx')).exists();
    _noNotif = await (await _flagFile('no_notif')).exists();
  } catch (_) {}
  _refreshSafeNote();
}

void _refreshSafeNote() {
  _safeNote = _noNotif ? 'Notifikasi dimatikan (ketuk untuk coba lagi)' : '';
}

Future<void> _resetSafety() async {
  await _disarmTry('no_fx');
  await _disarmTry('no_notif');
  _noFx = false;
  _noNotif = false;
  _refreshSafeNote();
  _hub.touch();
}

class _SafetyObs with WidgetsBindingObserver {
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.paused) {
      _disarmTry('try_fx');
      _disarmTry('try_notif');
    }
  }
}

abstract class _Eng extends ChangeNotifier {
  VideoPlayerValue get value;
  Future<void> play();
  Future<void> pause();
  Future<void> seekTo(Duration d);
  Future<void> setVolume(double v);
  Future<void> setPlaybackSpeed(double v);
  Future<void> shutdown();
}

class _VideoEng extends _Eng {
  _VideoEng(this.ctl) {
    ctl.addListener(notifyListeners);
  }
  final VideoPlayerController ctl;

  @override
  VideoPlayerValue get value => ctl.value;
  @override
  Future<void> play() => ctl.play();
  @override
  Future<void> pause() => ctl.pause();
  @override
  Future<void> seekTo(Duration d) => ctl.seekTo(d);
  @override
  Future<void> setVolume(double v) => ctl.setVolume(v);
  @override
  Future<void> setPlaybackSpeed(double v) => ctl.setPlaybackSpeed(v);
  @override
  Future<void> shutdown() async {
    ctl.removeListener(notifyListeners);
    await ctl.dispose();
  }
}

class _AudioEng extends _Eng {
  _AudioEng._(this.p, this.eq, this.loud);
  final ja.AudioPlayer p;
  final ja.AndroidEqualizer? eq;
  final ja.AndroidLoudnessEnhancer? loud;
  final List<StreamSubscription<dynamic>> _subs = [];
  ja.AndroidEqualizerParameters? _eqp;
  Duration _pos = Duration.zero;
  Duration _dur = Duration.zero;
  bool _playing = false;
  ja.ProcessingState _ps = ja.ProcessingState.idle;
  double _userSpeed = 1;
  double _userVol = 1;
  EditSpec? _spec;
  File? _orig; // berkas asli (tanpa efek)
  Duration _offset = Duration.zero; // awal potongan di lagu penuh
  Duration? _chunkLen; // != null berarti sedang memutar potongan hasil render
  bool _leaving = false;
  VoidCallback? onDry; // dipanggil saat kembali ke lagu asli (potongan habis)

  static Future<_AudioEng> open(File? f, {String? uri}) async {
    final useFx = _kNativeFx && !_noFx;
    if (useFx) await _armTry('try_fx');
    final eq = useFx ? ja.AndroidEqualizer() : null;
    final loud = useFx ? ja.AndroidLoudnessEnhancer() : null;
    final p = ja.AudioPlayer(
      audioPipeline: useFx
          ? ja.AudioPipeline(androidAudioEffects: [loud!, eq!])
          : null,
    );
    final e = _AudioEng._(p, eq, loud);
    e._orig = f;
    try {
      final d = uri != null
          ? await p.setAudioSource(ja.AudioSource.uri(Uri.parse(uri)))
          : await p.setFilePath(f!.path);
      e._dur = d ?? p.duration ?? Duration.zero;
      e._subs
        ..add(p.positionStream.listen((x) {
          e._pos = x;
          final cl = e._chunkLen;
          if (cl != null &&
              !e._leaving &&
              x >= cl - const Duration(milliseconds: 250)) {
            unawaited(e._leaveChunk(e._offset + x));
          }
          e.notifyListeners();
        }))
        ..add(p.durationStream.listen((x) {
          if (x != null && e._chunkLen == null) {
            e._dur = x;
            e.notifyListeners();
          }
        }))
        ..add(p.playerStateStream.listen((st) {
          e._playing = st.playing;
          e._ps = st.processingState;
          e.notifyListeners();
        }));
      try {
        // efek bawaan Android kadang lambat / tidak ada di sebagian HP:
        // jangan sampai menahan lagu untuk mulai diputar
        const t = Duration(seconds: 4);
        await eq?.setEnabled(true).timeout(t);
        await loud?.setEnabled(true).timeout(t);
        e._eqp = await eq?.parameters.timeout(t);
      } catch (_) {}
      if (useFx) {
        // lolos beberapa detik tanpa crash: aman
        Timer(const Duration(seconds: 6), () => _disarmTry('try_fx'));
      }
    } catch (_) {
      await p.dispose();
      rethrow;
    }
    return e;
  }

  @override
  VideoPlayerValue get value => VideoPlayerValue(
        duration: _dur,
        position: _pos + _offset,
        isInitialized: true,
        isPlaying: _playing && _ps != ja.ProcessingState.completed,
      );

  @override
  Future<void> play() async {
    if (p.processingState == ja.ProcessingState.completed) {
      await p.seek(Duration.zero);
    }
    unawaited(p.play()); // play() baru selesai saat lagu habis, jangan di-await
  }

  @override
  Future<void> pause() => p.pause();
  @override
  Future<void> seekTo(Duration d) async {
    final len = _chunkLen;
    if (len != null) {
      final rel = d - _offset;
      if (rel >= Duration.zero && rel < len - const Duration(seconds: 1)) {
        await p.seek(rel);
      } else {
        await _leaveChunk(d); // keluar dari potongan: kembali ke lagu asli
      }
      return;
    }
    await p.seek(d);
  }

  @override
  Future<void> setVolume(double v) {
    _userVol = v;
    return _applyAll();
  }

  @override
  Future<void> setPlaybackSpeed(double v) {
    _userSpeed = v;
    return _applyAll();
  }

  /// Terapkan tempo, nada, bass, volume dan gaya (EQ) secara real-time.
  Future<void> applySpec(EditSpec? s) {
    _spec = s;
    return _applyAll();
  }

  /// Ganti berkas sumber (lagu penuh) tanpa memutus pemutaran.
  Future<void> swapFile(File f, {Duration? at}) async {
    final abs = at ?? (_offset + p.position);
    final was = p.playing;
    _chunkLen = null;
    _offset = Duration.zero;
    _leaving = false;
    await p.setFilePath(f.path, initialPosition: abs);
    _pos = abs;
    if (was && !p.playing) unawaited(p.play());
    await _applyAll();
  }

  /// Putar potongan pendek hasil render (mulai dari [start], panjang [len])
  /// supaya efek terdengar hampir seketika. false bila sudah terlambat.
  Future<bool> loadChunk(File f, Duration start, Duration len) async {
    final rel = _offset + p.position - start;
    if (rel < Duration.zero || rel > len - const Duration(seconds: 3)) {
      return false;
    }
    final was = p.playing;
    _chunkLen = len;
    _offset = start;
    _leaving = false;
    await p.setFilePath(f.path, initialPosition: rel);
    _pos = rel;
    if (was && !p.playing) unawaited(p.play());
    await _applyAll();
    return true;
  }

  Future<void> _leaveChunk(Duration abs) async {
    final o = _orig;
    if (o == null || _leaving) return;
    _leaving = true;
    await swapFile(o, at: abs);
    onDry?.call();
    notifyListeners();
  }

  Future<void> _applyAll() async {
    final s = _spec;
    final speed = _cl(_userSpeed * (s?.speed ?? 1.0), .25, 4.0);
    final pitch = _cl(s?.pitch ?? 1.0, .5, 2.0);
    final vol = _userVol * (s?.volume ?? 1.0);
    try {
      await p.setSpeed(speed);
      await p.setPitch(pitch);
      await p.setVolume(vol > 1 ? 1.0 : vol);
      // di atas 100%: dikeraskan lewat Loudness Enhancer (dalam dB)
      await loud?.setTargetGain(vol > 1 ? 20 * math.log(vol) / math.ln10 : 0.0);
    } catch (e) {
      _diagErr = 'efek gagal: $e';
    }
    await _applyEq(s);
  }

  Future<void> _applyEq(EditSpec? s) async {
    final prm = _eqp;
    if (prm == null) return;
    final bass = s?.bass ?? 0.0;
    final lofi = s != null && s.style == 4;
    for (final b in prm.bands) {
      final f = b.centerFrequency;
      var g = 0.0;
      if (f < 150) {
        g += bass;
      } else if (f < 500) {
        g += bass * .5;
      }
      if (lofi) {
        if (f > 3500) {
          g -= 12;
        } else if (f > 1500) {
          g -= 4;
        }
        if (f < 100) g -= 6;
      }
      try {
        await b.setGain(_cl(g, prm.minDecibels, prm.maxDecibels));
      } catch (_) {}
    }
  }

  @override
  Future<void> shutdown() async {
    for (final x in _subs) {
      await x.cancel();
    }
    _subs.clear();
    await p.dispose();
  }
}

/// Buka langsung dari content:// (tanpa menyalin file ke cache). Penting untuk
/// file besar, mis. musik berdurasi 50 menit.
Future<_Eng> _openEngUri(String uri, bool video) async {
  if (!video) {
    try {
      final e = await _AudioEng.open(null, uri: uri);
      _diagEngine = 'just_audio';
      return e;
    } catch (e) {
      _diagErr = 'just_audio gagal: $e';
    }
  }
  final ctl = VideoPlayerController.contentUri(Uri.parse(uri));
  await ctl.initialize();
  _diagEngine = 'video_player';
  return _VideoEng(ctl);
}

Future<_Eng> _openEng(File f, bool video) async {
  if (!video) {
    try {
      final e = await _AudioEng.open(f);
      _diagEngine = 'just_audio';
      return e;
    } catch (e) {
      // cadangan: format yang tidak dikenali just_audio
      _diagErr = 'just_audio gagal: $e';
    }
  }
  final ctl = VideoPlayerController.file(f);
  await ctl.initialize();
  _diagEngine = 'video_player';
  return _VideoEng(ctl);
}

class _PlayerHub extends ChangeNotifier {
  _Eng? c;
  String title = '';
  bool video = false;
  bool visible = false;
  bool loading = false;
  String msg = '';
  String err = '';
  double volume = 1;
  double speed = 1;
  int session = 0;
  int _gen = 0;

  LibItem? item;
  List<LibItem> library = const [];
  void Function(LibItem old, LibItem neu)? onReplaced;
  bool shuffle = false;
  int repeat = 0; // 0 mati, 1 semua, 2 satu lagu
  bool _ended = false;
  bool _open = false;
  bool _notifAsked = false;

  void touch() => notifyListeners();

  Future<void> _askNotif() async {
    try {
      await _native.invokeMethod<bool>('notif');
    } catch (_) {}
  }
  final math.Random _rnd = math.Random();

  bool get ready => c != null && !loading && err.isEmpty;
  bool get isOpen => _open;

  // ---- Edit langsung: efek terdengar di lagu yang sedang diputar -----------
  EditSpec? liveSpec;
  String _liveKey = '';
  LibItem? _liveItem;
  double _liveSpeed = 1.0; // kecepatan berkas yang diputar vs berkas asli
  bool applying = false;
  String liveErr = '';
  Timer? _liveTimer;
  int _liveGen = 0;
  String _fxShown = ''; // filter render yang sedang terdengar; '' = asli
  String? _fxJob; // filter yang sedang dirender; null = tidak ada

  /// EditSpec milik lagu yang sedang diputar. Selama lagunya sama, pilihan
  /// gaya, tempo, nada, bass dan volume tetap tersimpan.
  EditSpec specFor(LibItem it) {
    if (liveSpec == null || _liveKey != it.key) {
      liveSpec?.removeListener(_onLiveSpec);
      liveSpec = EditSpec()..addListener(_onLiveSpec);
      _liveKey = it.key;
      _liveSpeed = 1.0;
      _fxShown = '';
      _fxJob = null;
    }
    _liveItem = it;
    return liveSpec!;
  }

  void _resetLive() {
    _liveTimer?.cancel();
    _liveGen++;
    liveSpec?.removeListener(_onLiveSpec);
    liveSpec = null;
    _liveKey = '';
    _liveItem = null;
    _liveSpeed = 1.0;
    _fxShown = '';
    _fxJob = null;
    applying = false;
    liveErr = '';
  }

  void _onLiveSpec() {
    final e = c;
    final sp = liveSpec;
    _liveTimer?.cancel();
    if (e is _AudioEng && sp != null) {
      // tempo, nada, bass, volume: langsung terdengar (real-time)
      unawaited(e.applySpec(sp));
      // hanya gema/putar (Slowed+reverb, 8D, Konser) yang dirender
      _liveTimer = Timer(const Duration(milliseconds: 450), _applyFx);
      return;
    }
    _liveTimer = Timer(const Duration(milliseconds: 450), _applyLive);
  }

  /// Efek gema/putar (Slowed+reverb, 8D, Konser) tidak bisa real-time, jadi
  /// dirender per potongan: 30 detik dari posisi sekarang dulu (hampir
  /// seketika), lalu seluruh lagu di belakang layar dan disambung.
  Future<void> _applyFx() async {
    final it = _liveItem;
    final sp = liveSpec;
    final eng = c;
    final cur = item;
    if (it == null || sp == null || eng is! _AudioEng) return;
    if (cur == null || cur.key != _liveKey || loading) return;
    final want = sp.renderFilter(bassVol: !_kNativeFx || _noFx) ?? '';
    if (want == _fxJob) return; // sedang dikerjakan
    if (want == _fxShown) {
      if (_fxJob != null) {
        // pilihan kembali ke yang sudah terdengar: batalkan render lain
        _liveGen++;
        _fxJob = null;
        applying = false;
        notifyListeners();
      }
      return;
    }
    final gen = ++_liveGen;
    final base = _gen;
    _fxJob = want;
    applying = true;
    liveErr = '';
    eng.onDry = () {
      _fxShown = ''; // potongan habis sebelum render penuh selesai
      notifyListeners();
    };
    notifyListeners();
    try {
      final src = await _resolveItemFile(it);
      eng._orig ??= src;
      if (want.isEmpty) {
        await eng.swapFile(src);
        _fxShown = '';
      } else {
        final fx = want;
        final tmp = await getTemporaryDirectory();
        final stamp = DateTime.now().millisecondsSinceEpoch;

        // 1) potongan pertama (cepat)
        final start = eng.value.position;
        final left = eng.value.duration - start;
        final len = left < const Duration(seconds: 30)
            ? left
            : const Duration(seconds: 30);
        if (len > const Duration(seconds: 5)) {
          final chunk = '${tmp.path}/fxc-$stamp.m4a';
          await _ffmpegRun([
            '-y',
            '-ss',
            (start.inMilliseconds / 1000).toStringAsFixed(3),
            '-i',
            src.path,
            '-t',
            (len.inMilliseconds / 1000).toStringAsFixed(3),
            '-vn',
            '-af',
            fx,
            '-c:a',
            'aac',
            '-b:a',
            '192k',
            chunk,
          ]);
          if (gen != _liveGen || base != _gen) return;
          if (await eng.loadChunk(File(chunk), start, len)) {
            _fxShown = want;
            applying = false; // sudah terdengar; sisanya di belakang layar
            notifyListeners();
          }
        }

        // 2) seluruh lagu
        final full = '${tmp.path}/fx-$stamp.m4a';
        await _ffmpegRun([
          '-y',
          '-i',
          src.path,
          '-vn',
          '-af',
          fx,
          '-c:a',
          'aac',
          '-b:a',
          '192k',
          full,
        ]);
        if (gen != _liveGen || base != _gen) return;
        await eng.swapFile(File(full));
        _fxShown = want;
      }
    } catch (e) {
      if (gen == _liveGen) {
        liveErr = '$e';
        _diagErr = 'render gagal: $e';
      }
    } finally {
      if (gen == _liveGen) {
        _fxJob = null;
        applying = false;
        notifyListeners();
      }
    }
  }

  /// Render ulang lagu dengan efek terpilih lalu ganti pemutar tanpa
  /// menghentikan lagu: posisi dan status putar dipertahankan.
  Future<void> _applyLive() async {
    final it = _liveItem;
    final spec = liveSpec;
    final cur = item;
    if (it == null || spec == null || cur == null || cur.key != _liveKey) {
      return;
    }
    if (loading) return;
    final gen = ++_liveGen;
    final base = _gen;
    applying = true;
    liveErr = '';
    notifyListeners();
    try {
      final old = c;
      final wasPlaying = old?.value.isPlaying ?? true;
      final posMs = old?.value.position.inMilliseconds ?? 0;
      final File f;
      final double newSpeed;
      if (!spec.changed) {
        f = await _resolveItemFile(it);
        newSpeed = 1.0;
      } else {
        final tmp = await getTemporaryDirectory();
        final ext = it.kind == 'video' ? 'mp4' : 'm4a';
        final out =
            '${tmp.path}/live-${DateTime.now().millisecondsSinceEpoch}.$ext';
        await _ffEdit(it, spec, out, preview: false, live: true);
        f = File(out);
        newSpeed = spec.speed;
      }
      if (gen != _liveGen || base != _gen) return;
      final origMs = posMs * _liveSpeed;
      final vc = VideoPlayerController.file(f);
      await vc.initialize();
      if (gen != _liveGen || base != _gen) {
        await vc.dispose();
        return;
      }
      await vc.setVolume(volume);
      await vc.setPlaybackSpeed(speed);
      await vc.seekTo(Duration(milliseconds: (origMs / newSpeed).round()));
      final ctl = _VideoEng(vc);
      await old?.pause();
      old?.removeListener(_tick);
      ctl.addListener(_tick);
      c = ctl;
      _liveSpeed = newSpeed;
      _ended = false;
      notifyListeners();
      if (wasPlaying) await ctl.play();
      if (old != null) {
        Future<void>.delayed(const Duration(milliseconds: 400), old.shutdown);
      }
    } catch (e) {
      if (gen == _liveGen) liveErr = '$e';
    } finally {
      if (gen == _liveGen) {
        applying = false;
        notifyListeners();
      }
    }
  }

  Future<void> _drop() async {
    final old = c;
    c = null;
    old?.removeListener(_tick);
    await old?.shutdown();
  }

  void _tick() {
    final v = c?.value;
    if (v != null) {
      if (v.isPlaying) {
        _ended = false;
      } else if (!_ended &&
          !loading &&
          v.duration > Duration.zero &&
          v.position >= v.duration - const Duration(milliseconds: 250)) {
        _ended = true;
        scheduleMicrotask(_onEnded);
      }
    }
    notifyListeners();
  }

  Future<void> _onEnded() async {
    if (repeat == 2) {
      _ended = false;
      await c?.seekTo(Duration.zero);
      await c?.play();
      return;
    }
    final q = _queue;
    if (item == null || q.isEmpty) return;
    if (repeat == 1 || shuffle || _idx < q.length - 1) await next();
  }

  Future<void> play({
    required String title,
    required bool video,
    required Future<File> Function(void Function(String)) source,
    LibItem? item,
    String? directUri,
  }) async {
    final gen = ++_gen;
    _resetLive();
    if (!_notifAsked) {
      _notifAsked = true;
      unawaited(_askNotif());
    }
    this.title = title;
    this.video = video;
    this.item = item;
    visible = true;
    loading = true;
    _ended = false;
    msg = 'Menyiapkan...';
    err = '';
    session++;
    notifyListeners();
    await _drop();
    try {
      _Eng? opened;
      if (directUri != null) {
        // putar langsung dari lokasi aslinya; bila gagal baru salin ke cache
        try {
          opened = await _openEngUri(directUri, video)
              .timeout(const Duration(seconds: 45));
        } catch (_) {}
      }
      if (gen != _gen) {
        await opened?.shutdown();
        return;
      }
      if (opened == null) {
        final f = await source((m) {
          if (gen == _gen) {
            msg = m;
            notifyListeners();
          }
        });
        if (gen != _gen) return;
        opened = await _openEng(f, video);
      }
      final ctl = opened;
      if (gen != _gen) {
        await ctl.shutdown();
        return;
      }
      await ctl.setVolume(volume);
      await ctl.setPlaybackSpeed(speed);
      ctl.addListener(_tick);
      c = ctl;
      loading = false;
      notifyListeners();
      await ctl.play();
    } catch (e) {
      if (gen != _gen) return;
      loading = false;
      err = '$e';
      notifyListeners();
    }
  }

  /// Putar item Pustaka. Cover = foto profil pembuat.
  Future<void> playItem(LibItem it) async {
    final hasFile = it.path.isNotEmpty && await File(it.path).exists();
    await play(
      title: it.shownTitle,
      video: it.kind == 'video',
      item: it,
      directUri: (!hasFile && it.uri.isNotEmpty) ? it.uri : null,
      source: (_) => _resolveItemFile(it),
    );
  }

  List<LibItem> get _queue => [
        for (final i in library)
          if (i.kind != 'image') i,
      ];

  int get _idx {
    final it = item;
    if (it == null) return -1;
    return _queue.indexWhere((x) => x.uri == it.uri && x.name == it.name);
  }

  Future<void> next() async {
    final q = _queue;
    if (q.isEmpty || item == null) return;
    final i = _idx;
    int n;
    if (shuffle && q.length > 1) {
      do {
        n = _rnd.nextInt(q.length);
      } while (n == i);
    } else {
      n = (i + 1) % q.length;
    }
    await playItem(q[n]);
  }

  Future<void> prev() async {
    final x = c;
    if (x != null && x.value.position > const Duration(seconds: 3)) {
      await x.seekTo(Duration.zero);
      return;
    }
    final q = _queue;
    if (q.isEmpty || item == null) return;
    final i = _idx;
    int n;
    if (shuffle && q.length > 1) {
      do {
        n = _rnd.nextInt(q.length);
      } while (n == i);
    } else {
      n = (i - 1 + q.length) % q.length;
    }
    await playItem(q[n]);
  }

  void toggleShuffle() {
    shuffle = !shuffle;
    notifyListeners();
  }

  void cycleRepeat() {
    repeat = (repeat + 1) % 3;
    notifyListeners();
  }

  Future<void> toggle() async {
    final x = c;
    if (x == null || !ready) return;
    if (x.value.isPlaying) {
      await x.pause();
    } else {
      if (x.value.position >= x.value.duration) {
        await x.seekTo(Duration.zero);
      }
      _ended = false;
      await x.play();
    }
  }

  void seek(int ms) {
    _ended = false;
    c?.seekTo(Duration(milliseconds: ms));
  }

  void setVolume(double v) {
    volume = _cl(v, 0, 1);
    c?.setVolume(volume);
    notifyListeners();
  }

  void setSpeed(double v) {
    speed = _cl(v, .5, 2.0);
    c?.setPlaybackSpeed(speed);
    notifyListeners();
  }

  /// Buka pemutar layar penuh (rute sendiri, jadi menu bisa muncul di atasnya).
  void expand() {
    if (_open || !visible) return;
    final nav = _navKey.currentState;
    if (nav == null) return;
    _open = true;
    nav.push(_PlayerRoute()).whenComplete(() => _open = false);
  }

  void collapse() {
    if (_open) _navKey.currentState?.maybePop();
  }

  Future<void> close() async {
    collapse();
    _gen++;
    _resetLive();
    visible = false;
    loading = false;
    err = '';
    item = null;
    notifyListeners();
    await _drop();
  }

  Future<void> fail(String title, String message) async {
    _gen++;
    _resetLive();
    await _drop();
    this.title = title;
    video = false;
    item = null;
    visible = true;
    loading = false;
    err = message;
    session++;
    notifyListeners();
  }
}

final _PlayerHub _hub = _PlayerHub();

// ===========================================================================
// Notifikasi media (layar kunci / bar notifikasi) + tombol headset.
// Mengikuti keadaan _hub: judul, artis, cover, putar/jeda, posisi.
// ===========================================================================

class _TbHandler extends asv.BaseAudioHandler with asv.SeekHandler {
  String _sig = '';
  Duration _lastPos = Duration.zero;
  DateTime _lastAt = DateTime.now();
  bool _lastPlaying = false;
  double _lastSpeed = 1;
  int _lastDurMs = -1;
  bool _armed = false;

  /// Dipanggil tiap _hub berubah; hanya mendorong ke notifikasi bila ada
  /// perubahan berarti (lagu, putar/jeda, kecepatan, atau loncat posisi).
  void sync() {
    final c = _hub.c;
    final it = _hub.item;
    if (c == null && !_hub.loading) {
      if (_sig != 'idle') {
        _sig = 'idle';
        _lastPlaying = false;
        _lastDurMs = -1;
        mediaItem.add(null);
        playbackState.add(asv.PlaybackState(
          processingState: asv.AudioProcessingState.idle,
          playing: false,
        ));
      }
      return;
    }
    final v = c?.value;
    final playing = v?.isPlaying ?? false;
    final pos = v?.position ?? Duration.zero;
    final dur = v?.duration ?? Duration.zero;
    final eff = _hub.speed *
        ((c is _AudioEng ? _hub.liveSpec?.speed : null) ?? 1.0);
    final key = '${it?.key ?? _hub.title}|${_hub.loading}';
    var push = false;
    if (key != _sig) {
      _sig = key;
      push = true;
      final cover = it?.coverPath ?? '';
      _lastDurMs = dur.inMilliseconds;
      mediaItem.add(asv.MediaItem(
        id: it?.key ?? _hub.title,
        title: it?.shownTitle ?? _hub.title,
        artist: it?.shownArtist,
        artUri: cover.isNotEmpty && File(cover).existsSync()
            ? Uri.file(cover)
            : null,
        duration: dur > Duration.zero ? dur : null,
      ));
    } else if (dur.inMilliseconds > 0 && dur.inMilliseconds != _lastDurMs) {
      _lastDurMs = dur.inMilliseconds;
      mediaItem.add(mediaItem.value?.copyWith(duration: dur));
      push = true;
    }
    if (playing != _lastPlaying || eff != _lastSpeed) push = true;
    final expected = _lastPos +
        (_lastPlaying
            ? Duration(
                milliseconds: (DateTime.now()
                            .difference(_lastAt)
                            .inMilliseconds *
                        _lastSpeed)
                    .round())
            : Duration.zero);
    if ((pos - expected).inMilliseconds.abs() > 1500) push = true; // geser
    if (!push) return;
    if (playing && !_armed) {
      // layanan notifikasi baru dimulai: awasi apakah aman
      _armed = true;
      unawaited(_armTry('try_notif'));
      Timer(const Duration(seconds: 8), () => _disarmTry('try_notif'));
    }
    _lastPos = pos;
    _lastAt = DateTime.now();
    _lastPlaying = playing;
    _lastSpeed = eff;
    playbackState.add(asv.PlaybackState(
      controls: [
        asv.MediaControl.skipToPrevious,
        playing ? asv.MediaControl.pause : asv.MediaControl.play,
        asv.MediaControl.skipToNext,
      ],
      systemActions: const {
        asv.MediaAction.seek,
        asv.MediaAction.seekForward,
        asv.MediaAction.seekBackward,
      },
      androidCompactActionIndices: const [0, 1, 2],
      processingState: _hub.loading
          ? asv.AudioProcessingState.loading
          : asv.AudioProcessingState.ready,
      playing: playing,
      updatePosition: pos,
      bufferedPosition: pos,
      speed: playing ? eff : 0.0,
      queueIndex: 0,
    ));
  }

  @override
  Future<void> play() async {
    final c = _hub.c;
    if (c != null && !c.value.isPlaying) await _hub.toggle();
  }

  @override
  Future<void> pause() async {
    final c = _hub.c;
    if (c != null && c.value.isPlaying) await _hub.toggle();
  }

  @override
  Future<void> skipToNext() => _hub.next();
  @override
  Future<void> skipToPrevious() => _hub.prev();
  @override
  Future<void> seek(Duration position) async => _hub.seek(position.inMilliseconds);
  @override
  Future<void> stop() => _hub.close();
}

// ===========================================================================
// Pemutar mini
// ===========================================================================

Widget _coverCircle(LibItem? it, double size) {
  final cover = it?.coverPath ?? '';
  Widget ph() => Container(
        color: _w(.10),
        child: Icon(
          it?.kind == 'video' ? Icons.movie_rounded : Icons.music_note_rounded,
          size: size * .46,
          color: Colors.white70,
        ),
      );
  return ClipOval(
    child: SizedBox(
      width: size,
      height: size,
      child: cover.isEmpty
          ? ph()
          : Image.file(
              File(cover),
              fit: BoxFit.cover,
              cacheWidth: (size * 3).round(),
              errorBuilder: (_, __, ___) => ph(),
            ),
    ),
  );
}

class TpMiniPlayer extends StatelessWidget {
  const TpMiniPlayer({super.key});

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: _hub,
      builder: (context, _) {
        if (!_hub.visible) return const SizedBox.shrink();
        final playing = _hub.c?.value.isPlaying ?? false;
        final it = _hub.item;
        final hasErr = _hub.err.isNotEmpty;
        return TweenAnimationBuilder<double>(
          key: ValueKey(_hub.session),
          tween: Tween<double>(begin: 0, end: 1),
          duration: const Duration(milliseconds: 380),
          curve: Curves.easeOutCubic,
          builder: (context, t, child) => Opacity(
            opacity: _cl(t, 0, 1),
            child: Transform.translate(
              offset: Offset(0, 26 * (1 - t)),
              child: child,
            ),
          ),
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: _hub.expand,
            onVerticalDragEnd: (d) {
              final v = d.primaryVelocity ?? 0;
              if (v < -250) {
                _hub.expand();
              } else if (v > 250) {
                _hub.close();
              }
            },
            child: RepaintBoundary(
              child: _TpGlassBox(
                radius: 38,
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(10, 8, 10, 8),
                  child: Row(
                    children: [
                      _coverCircle(it, 54),
                      const SizedBox(width: 12),
                      Expanded(
                        child: hasErr
                            ? Text(
                                _hub.err,
                                maxLines: 3,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(
                                    color: _muted, fontSize: 12.5),
                              )
                            : Column(
                                mainAxisSize: MainAxisSize.min,
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  TpMarquee(
                                    _hub.title,
                                    style: const TextStyle(
                                      fontSize: 16,
                                      fontWeight: FontWeight.w700,
                                    ),
                                  ),
                                  const SizedBox(height: 2),
                                  Text(
                                    _hub.ready || it != null
                                        ? (it?.shownArtist ?? '')
                                        : _hub.msg,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: const TextStyle(
                                        color: _muted, fontSize: 13),
                                  ),
                                ],
                              ),
                      ),
                      const SizedBox(width: 8),
                      GestureDetector(
                        onTap: _hub.toggle,
                        child: Container(
                          width: 46,
                          height: 46,
                          decoration: const BoxDecoration(
                            color: Colors.white,
                            shape: BoxShape.circle,
                          ),
                          child: _hub.loading
                              ? const Padding(
                                  padding: EdgeInsets.all(13),
                                  child: CircularProgressIndicator(
                                    strokeWidth: 2.4,
                                    color: Color(0xFF101114),
                                  ),
                                )
                              : Icon(
                                  playing
                                      ? Icons.pause_rounded
                                      : Icons.play_arrow_rounded,
                                  size: 30,
                                  color: const Color(0xFF101114),
                                ),
                        ),
                      ),
                      if (it != null)
                        IconButton(
                          padding: EdgeInsets.zero,
                          constraints:
                              const BoxConstraints(minWidth: 44, minHeight: 46),
                          onPressed: _hub.next,
                          icon: const Icon(Icons.fast_forward_rounded,
                              size: 30),
                        ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}

// ===========================================================================
// Pemutar layar penuh: cover besar, geser ke bawah / tutup = jadi mini lagi
// ===========================================================================

class _PlayerRoute extends PopupRoute<void> {
  @override
  Color? get barrierColor => null;

  @override
  bool get barrierDismissible => false;

  @override
  String? get barrierLabel => null;

  @override
  Duration get transitionDuration => const Duration(milliseconds: 380);

  @override
  Duration get reverseTransitionDuration => const Duration(milliseconds: 300);

  @override
  Widget buildPage(BuildContext context, Animation<double> animation,
          Animation<double> secondaryAnimation) =>
      const _PlayerPage();

  @override
  Widget buildTransitions(BuildContext context, Animation<double> animation,
      Animation<double> secondaryAnimation, Widget child) {
    final c = CurvedAnimation(
      parent: animation,
      curve: Curves.easeOutCubic,
      reverseCurve: Curves.easeInCubic,
    );
    return SlideTransition(
      position: Tween<Offset>(begin: const Offset(0, 1), end: Offset.zero)
          .animate(c),
      child: child,
    );
  }
}

class _PlayerPage extends StatefulWidget {
  const _PlayerPage();

  @override
  State<_PlayerPage> createState() => _PlayerPageState();
}

class _PlayerPageState extends State<_PlayerPage> {
  static const Color _defTint = Color(0xFF2A1F1A);
  Color _tint = _defTint;
  String _tintFor = '';

  /// Warna gradasi bawah mengikuti cover. Video tanpa cover memakai warna
  /// dari satu gambar videonya.
  void _loadTint(LibItem? it) {
    final cover = it?.coverPath ?? '';
    final key = cover.isNotEmpty
        ? cover
        : (it != null && it.kind == 'video' ? 'video:${it.key}' : '');
    if (key == _tintFor) return;
    _tintFor = key;
    if (key.isEmpty) {
      _tint = _defTint;
      return;
    }
    final f = cover.isNotEmpty ? _tintOf(cover) : _tintOfVideo(it!);
    f.then((c) {
      if (mounted && _tintFor == key) setState(() => _tint = c);
    });
  }

  AnimationController? get _ac => ModalRoute.of(context)?.controller;

  void _dragUpdate(DragUpdateDetails d) {
    final c = _ac;
    if (c == null) return;
    final h = MediaQuery.of(context).size.height;
    c.value = (c.value - d.delta.dy / h).clamp(0.0, 1.0);
  }

  void _dragEnd(DragEndDetails d) {
    final c = _ac;
    if (c == null) return;
    if (d.velocity.pixelsPerSecond.dy > 650 || c.value < .7) {
      Navigator.of(context).maybePop();
    } else {
      c.forward();
    }
  }

  void _soundMenu(BuildContext ctx) {
    showTpMenu(
      ctx,
      anchor: _rectOf(ctx),
      listenable: _hub,
      width: 270,
      pages: () => {
        'root': TpPage('', [
          TpSlide(
            label: 'Tempo',
            valueText: '${_hub.speed.toStringAsFixed(2)}×',
            value: (_hub.speed - .5) / 1.5,
            onChanged: (n) => _hub.setSpeed(
              _cl(((.5 + 1.5 * n) / .05).round() * .05, .5, 2.0),
            ),
          ),
          TpSlide(
            label: 'Volume',
            valueText: '${(_hub.volume * 100).round()}%',
            value: _hub.volume,
            onChanged: _hub.setVolume,
          ),
          const TpNote('Bass, gaya suara dan nada ada di menu Edit.'),
          TpNote(_diagText()),
          const TpDivider(),
          TpItem(
            title: 'Atur ulang tempo',
            icon: Icons.restart_alt_rounded,
            onTap: () => _hub.setSpeed(1),
          ),
        ]),
      },
    );
  }

  void _editMenu(BuildContext ctx) {
    final it = _hub.item;
    if (it == null) return;
    openEditMenu(
      ctx,
      it,
      _rectOf(ctx),
      onReplaced: (o, n) => _hub.onReplaced?.call(o, n),
    );
  }

  Widget _round(BuildContext ctx, IconData icon, void Function(BuildContext) f) {
    return GestureDetector(
      onTap: () => f(ctx),
      child: Container(
        width: 42,
        height: 42,
        decoration: BoxDecoration(
          color: Colors.white.withAlpha(36),
          shape: BoxShape.circle,
        ),
        child: Icon(icon, size: 22),
      ),
    );
  }

  Widget _ctl(IconData icon, VoidCallback? onTap,
      {bool active = false, double size = 24, double box = 44}) {
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: onTap,
      child: Container(
        width: box,
        height: box,
        decoration: BoxDecoration(
          color: active ? Colors.white.withAlpha(40) : Colors.transparent,
          shape: BoxShape.circle,
        ),
        child: Icon(icon, size: size, color: active ? Colors.white : Colors.white70),
      ),
    );
  }

  Widget _media(double h, double topPad) {
    final it = _hub.item;
    final cover = it?.coverPath ?? '';
    final c = _hub.c;

    Widget coverImg(double opacity) => cover.isEmpty
        ? Container(
            decoration: BoxDecoration(
              gradient: LinearGradient(
                begin: Alignment.topCenter,
                end: Alignment.bottomCenter,
                colors: [Color.lerp(_tint, Colors.white, .12)!, _tint],
              ),
            ),
            child: Center(
              child: Icon(
                _hub.video ? Icons.movie_rounded : Icons.music_note_rounded,
                size: 120,
                color: Colors.white24,
              ),
            ),
          )
        : Opacity(
            opacity: opacity,
            child: Image.file(
              File(cover),
              fit: BoxFit.cover,
              cacheWidth: 1080,
              errorBuilder: (_, __, ___) => Container(color: _tint),
            ),
          );

    Widget body;
    if (_hub.video && _hub.ready && c is _VideoEng) {
      body = Stack(
        fit: StackFit.expand,
        children: [
          coverImg(.32),
          Padding(
            padding: EdgeInsets.only(top: topPad + 104, bottom: 40),
            child: GestureDetector(
              onTap: _hub.toggle,
              child: FittedBox(
                fit: BoxFit.contain,
                child: SizedBox(
                  width: c.value.size.width,
                  height: c.value.size.height,
                  child: VideoPlayer(c.ctl),
                ),
              ),
            ),
          ),
        ],
      );
    } else {
      body = coverImg(1);
    }

    return SizedBox(
      height: h,
      child: Stack(
        fit: StackFit.expand,
        children: [
          body,
          if (!_hub.ready)
            Center(
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 36),
                child: _hub.err.isNotEmpty
                    ? Text(
                        _hub.err,
                        textAlign: TextAlign.center,
                        style: const TextStyle(
                            color: Colors.white, fontSize: 14, height: 1.4),
                      )
                    : Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          const CircularProgressIndicator(),
                          const SizedBox(height: 14),
                          Text(_hub.msg,
                              textAlign: TextAlign.center,
                              style: const TextStyle(color: Colors.white70)),
                        ],
                      ),
              ),
            ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final mq = MediaQuery.of(context);
    final H = mq.size.height;
    // Jarak mengikuti proporsi layar (acuan: layar setinggi 868 dp).
    final k = (H / 868).clamp(.85, 1.25).toDouble();
    return AnimatedBuilder(
      animation: _hub,
      builder: (context, _) {
        final it = _hub.item;
        _loadTint(it);
        final v = _hub.c?.value;
        final dur = (v?.duration.inMilliseconds ?? 0).toDouble();
        final pos = _cl((v?.position.inMilliseconds ?? 0).toDouble(), 0, dur);
        final playing = v?.isPlaying ?? false;
        final mediaH = H * .60;
        final canEdit = it != null && it.kind != 'image';
        final live = _hub.liveSpec;
        final chip = _hub.liveErr.isNotEmpty
            ? 'Gagal: ${_hub.liveErr.replaceAll('\n', ' ')}'
            : _hub.applying
                ? 'Menerapkan efek...'
                : (live != null && live.soundChanged)
                    ? _soundSummary(live)
                    : _safeNote;

        SliderThemeData sl() => SliderTheme.of(context).copyWith(
              trackHeight: 5,
              activeTrackColor: Colors.white,
              inactiveTrackColor: Colors.white24,
              thumbShape: SliderComponentShape.noThumb,
              overlayShape: SliderComponentShape.noOverlay,
              trackShape: const RoundedRectSliderTrackShape(),
            );

        return TweenAnimationBuilder<Color?>(
          tween: ColorTween(end: _tint),
          duration: const Duration(milliseconds: 450),
          builder: (context, tintAnim, _) {
            final tint = tintAnim ?? _tint;
            final deep = Color.lerp(tint, Colors.black, .55)!;
            return GestureDetector(
              behavior: HitTestBehavior.opaque,
              onVerticalDragUpdate: _dragUpdate,
              onVerticalDragEnd: _dragEnd,
              child: Material(
                color: Colors.transparent,
                child: DecoratedBox(
                  // Gradasi bawah: warna cover, makin ke bawah makin gelap
                  decoration: BoxDecoration(
                    gradient: LinearGradient(
                      begin: Alignment.topCenter,
                      end: Alignment.bottomCenter,
                      colors: [tint, tint, deep],
                      stops: const [0, .60, 1],
                    ),
                  ),
                  child: Stack(
                    children: [
                      Positioned(
                        top: 0,
                        left: 0,
                        right: 0,
                        child: _media(mediaH, mq.padding.top),
                      ),
                      // Peredam atas (supaya teks terbaca)
                      Positioned(
                        top: 0,
                        left: 0,
                        right: 0,
                        height: 170,
                        child: const IgnorePointer(
                          child: DecoratedBox(
                            decoration: BoxDecoration(
                              gradient: LinearGradient(
                                begin: Alignment.topCenter,
                                end: Alignment.bottomCenter,
                                colors: [Color(0x99000000), Color(0x00000000)],
                              ),
                            ),
                          ),
                        ),
                      ),
                      // Peralihan cover ke warna gradasi
                      Positioned(
                        top: mediaH - 250,
                        left: 0,
                        right: 0,
                        height: 250,
                        child: IgnorePointer(
                          child: DecoratedBox(
                            decoration: BoxDecoration(
                              gradient: LinearGradient(
                                begin: Alignment.topCenter,
                                end: Alignment.bottomCenter,
                                colors: [
                                  tint.withAlpha(0),
                                  tint.withAlpha(170),
                                  tint,
                                ],
                                stops: const [0, .6, 1],
                              ),
                            ),
                          ),
                        ),
                      ),
                      // Kepala
                      Positioned(
                        top: mq.padding.top + 10,
                        left: 22,
                        right: 70,
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            const Text(
                              'Sedang diputar',
                              style: TextStyle(
                                fontSize: 14,
                                color: Colors.white,
                                shadows: [
                                  Shadow(blurRadius: 8, color: Colors.black54)
                                ],
                              ),
                            ),
                            const SizedBox(height: 2),
                            Text(
                              it?.shownArtist ?? 'Toolbox',
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(
                                fontSize: 22,
                                height: 1.1,
                                fontWeight: FontWeight.w800,
                                fontStyle: FontStyle.italic,
                                shadows: [
                                  Shadow(blurRadius: 10, color: Colors.black54)
                                ],
                              ),
                            ),
                          ],
                        ),
                      ),
                      Positioned(
                        top: mq.padding.top + 2,
                        right: 8,
                        child: IconButton(
                          iconSize: 30,
                          onPressed: () => Navigator.of(context).maybePop(),
                          icon: const Icon(Icons.keyboard_arrow_down_rounded),
                        ),
                      ),
                      // Kontrol: posisinya mengikuti proporsi layar, bagian
                      // paling bawah sengaja dikosongkan.
                      Positioned(
                        top: H * .596,
                        left: 22,
                        right: 22,
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            SizedBox(
                              height: 42,
                              child: Row(
                                children: [
                                  Expanded(
                                    child: Column(
                                      mainAxisAlignment:
                                          MainAxisAlignment.center,
                                      crossAxisAlignment:
                                          CrossAxisAlignment.start,
                                      children: [
                                        TpMarquee(
                                          _hub.title,
                                          style: const TextStyle(
                                            fontSize: 20,
                                            fontWeight: FontWeight.w700,
                                          ),
                                        ),
                                        Text(
                                          it?.shownArtist ?? '',
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: const TextStyle(
                                            fontSize: 16,
                                            color: Color(0xFFC9CBD2),
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                  const SizedBox(width: 12),
                                  Builder(
                                    builder: (ctx) => _round(ctx,
                                        Icons.graphic_eq_rounded, _soundMenu),
                                  ),
                                  if (canEdit) ...[
                                    const SizedBox(width: 8),
                                    Builder(
                                      builder: (ctx) => _round(
                                          ctx, Icons.tune_rounded, _editMenu),
                                    ),
                                  ],
                                ],
                              ),
                            ),
                            SizedBox(height: 47 * k),
                            SizedBox(
                              height: 28,
                              child: SliderTheme(
                                data: sl(),
                                child: Slider(
                                  value: pos,
                                  min: 0,
                                  max: dur <= 0 ? 1 : dur,
                                  onChanged: dur <= 0
                                      ? null
                                      : (x) => _hub.seek(x.round()),
                                ),
                              ),
                            ),
                            SizedBox(height: 6 * k),
                            Padding(
                              padding: const EdgeInsets.symmetric(horizontal: 6),
                              child: SizedBox(
                                height: 24,
                                child: Row(
                                  children: [
                                    Text(_fmt(Duration(milliseconds: pos.round())),
                                        style: const TextStyle(
                                            color: Colors.white70,
                                            fontSize: 13)),
                                    Expanded(
                                      child: Center(
                                        child: chip.isEmpty
                                            ? const SizedBox.shrink()
                                            : GestureDetector(
                                                onTap: chip == _safeNote
                                                    ? _resetSafety
                                                    : null,
                                                child: Container(
                                                padding:
                                                    const EdgeInsets.symmetric(
                                                        horizontal: 10,
                                                        vertical: 2),
                                                decoration: BoxDecoration(
                                                  borderRadius:
                                                      BorderRadius.circular(12),
                                                  border: Border.all(
                                                      color: Colors.white24),
                                                ),
                                                child: Text(
                                                  chip,
                                                  maxLines: 1,
                                                  overflow:
                                                      TextOverflow.ellipsis,
                                                  style: const TextStyle(
                                                      color: Colors.white70,
                                                      fontSize: 12),
                                                ),
                                              ),
                                              ),
                                      ),
                                    ),
                                    Text(
                                        '-${_fmt(Duration(milliseconds: (dur - pos).round()))}',
                                        style: const TextStyle(
                                            color: Colors.white70,
                                            fontSize: 13)),
                                  ],
                                ),
                              ),
                            ),
                            SizedBox(height: 12 * k),
                            SizedBox(
                              height: 60,
                              child: Row(
                                mainAxisAlignment:
                                    MainAxisAlignment.spaceBetween,
                                children: [
                                  _ctl(Icons.shuffle_rounded, _hub.toggleShuffle,
                                      active: _hub.shuffle),
                                  _ctl(Icons.fast_rewind_rounded, _hub.prev,
                                      size: 40, box: 52),
                                  GestureDetector(
                                    onTap: _hub.toggle,
                                    child: SizedBox(
                                      width: 60,
                                      height: 60,
                                      child: _hub.loading
                                          ? const Padding(
                                              padding: EdgeInsets.all(16),
                                              child: CircularProgressIndicator(
                                                  strokeWidth: 3),
                                            )
                                          : Icon(
                                              playing
                                                  ? Icons.pause_rounded
                                                  : Icons.play_arrow_rounded,
                                              size: 60,
                                            ),
                                    ),
                                  ),
                                  _ctl(Icons.fast_forward_rounded, _hub.next,
                                      size: 40, box: 52),
                                  _ctl(
                                    _hub.repeat == 2
                                        ? Icons.repeat_one_rounded
                                        : Icons.repeat_rounded,
                                    _hub.cycleRepeat,
                                    active: _hub.repeat != 0,
                                  ),
                                ],
                              ),
                            ),
                            SizedBox(height: 21 * k),
                            SizedBox(
                              height: 28,
                              child: Row(
                                children: [
                                  const Icon(Icons.volume_mute_rounded,
                                      size: 22, color: Colors.white70),
                                  Expanded(
                                    child: SliderTheme(
                                      data: sl(),
                                      child: Slider(
                                        value: _hub.volume,
                                        onChanged: _hub.setVolume,
                                      ),
                                    ),
                                  ),
                                  const Icon(Icons.volume_up_rounded,
                                      size: 22, color: Colors.white70),
                                ],
                              ),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            );
          },
        );
      },
    );
  }
}

// ===========================================================================
// Pustaka: menu di samping item (ketuk / tahan)
// ===========================================================================

Future<File> _resolveItemFile(LibItem it) async {
  if (it.path.isNotEmpty && await File(it.path).exists()) return File(it.path);
  if (it.uri.isEmpty) throw Exception('File tidak ditemukan');
  final p = await _native.invokeMethod<String>('cache', {
    'uri': it.uri,
    'name': it.name,
  });
  if (p == null) throw Exception('File tidak bisa dibaca');
  return File(p);
}

// ===========================================================================
// Popup kaca ringan (liquid_glass_easy, mode lite)
//
// Dipakai untuk dialog di tengah layar: proses edit, kartu, konfirmasi.
// Sengaja TIDAK memakai GlassDialog (shader + capture layar = berat). Di sini
// hanya satu blur kecil di balik panel, latar gelap polos tanpa blur, dan
// animasi cukup fade + skala, jadi tetap mulus di HP biasa.
// ===========================================================================

class TpSheetAction {
  const TpSheetAction(this.label, this.onTap, {this.primary = false});
  final String label;
  final VoidCallback onTap;
  final bool primary;
}

final ValueNotifier<bool> _neverLocked = ValueNotifier<bool>(false);

Future<void> showTpSheet(
  BuildContext context, {
  required String title,
  String? subtitle,
  required Widget child,
  List<TpSheetAction> actions = const [],
  ValueListenable<bool>? locked,
}) {
  HapticFeedback.selectionClick();
  return Navigator.of(context, rootNavigator: true).push<void>(
    _TpSheetRoute(
      title: title,
      subtitle: subtitle,
      content: child,
      actions: actions,
      locked: locked ?? _neverLocked,
    ),
  );
}

class _TpSheetRoute extends PopupRoute<void> {
  _TpSheetRoute({
    required this.title,
    required this.subtitle,
    required this.content,
    required this.actions,
    required this.locked,
  });
  final String title;
  final String? subtitle;
  final Widget content;
  final List<TpSheetAction> actions;
  final ValueListenable<bool> locked;

  @override
  Color? get barrierColor => const Color(0x73000000);

  @override
  bool get barrierDismissible => true;

  @override
  String? get barrierLabel => 'Tutup';

  @override
  Duration get transitionDuration => const Duration(milliseconds: 240);

  @override
  Duration get reverseTransitionDuration => const Duration(milliseconds: 160);

  @override
  Widget buildPage(BuildContext context, Animation<double> animation,
      Animation<double> secondaryAnimation) {
    return _TpSheetBody(
      title: title,
      subtitle: subtitle,
      content: content,
      actions: actions,
      locked: locked,
    );
  }

  @override
  Widget buildTransitions(BuildContext context, Animation<double> animation,
      Animation<double> secondaryAnimation, Widget child) {
    final c = CurvedAnimation(
      parent: animation,
      curve: Curves.easeOutCubic,
      reverseCurve: Curves.easeInCubic,
    );
    return FadeTransition(
      opacity: c,
      child: ScaleTransition(
        scale: Tween<double>(begin: .94, end: 1).animate(c),
        child: child,
      ),
    );
  }
}

class _TpSheetBody extends StatelessWidget {
  const _TpSheetBody({
    required this.title,
    required this.subtitle,
    required this.content,
    required this.actions,
    required this.locked,
  });
  final String title;
  final String? subtitle;
  final Widget content;
  final List<TpSheetAction> actions;
  final ValueListenable<bool> locked;

  @override
  Widget build(BuildContext context) {
    final mq = MediaQuery.of(context);
    final maxH = mq.size.height - mq.viewInsets.bottom - mq.padding.vertical - 40;
    return Center(
      child: Padding(
        padding: EdgeInsets.fromLTRB(20, 20, 20, 20 + mq.viewInsets.bottom),
        child: ConstrainedBox(
          constraints: BoxConstraints(maxWidth: 380, maxHeight: maxH),
          child: ValueListenableBuilder<bool>(
            valueListenable: locked,
            builder: (context, isLocked, _) => PopScope(
              canPop: !isLocked,
              child: RepaintBoundary(
                child: _TpGlassBox(
                  radius: 30,
                  blur: 8,
                  child: Material(
                    type: MaterialType.transparency,
                    child: Padding(
                      padding: const EdgeInsets.fromLTRB(20, 20, 20, 18),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          Text(
                            title,
                            textAlign: TextAlign.center,
                            style: const TextStyle(
                              fontSize: 19,
                              fontWeight: FontWeight.w800,
                            ),
                          ),
                          if (subtitle != null && subtitle!.isNotEmpty)
                            Padding(
                              padding: const EdgeInsets.only(top: 4),
                              child: Text(
                                subtitle!,
                                textAlign: TextAlign.center,
                                maxLines: 2,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(
                                    color: _muted, fontSize: 13),
                              ),
                            ),
                          const SizedBox(height: 14),
                          Flexible(
                            child: SingleChildScrollView(child: content),
                          ),
                          if (actions.isNotEmpty) ...[
                            const SizedBox(height: 16),
                            Row(
                              children: [
                                for (var i = 0; i < actions.length; i++) ...[
                                  if (i > 0) const SizedBox(width: 10),
                                  Expanded(child: _SheetBtn(actions[i])),
                                ],
                              ],
                            ),
                          ],
                        ],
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
}

class _SheetBtn extends StatelessWidget {
  const _SheetBtn(this.a);
  final TpSheetAction a;

  @override
  Widget build(BuildContext context) {
    return TpPressable(
      scale: .96,
      onTap: a.onTap,
      child: Container(
        height: 46,
        alignment: Alignment.center,
        decoration: BoxDecoration(
          color: a.primary ? _w(.92) : _w(.10),
          borderRadius: BorderRadius.circular(23),
          border: Border.all(color: a.primary ? _w(.92) : _w(.16)),
        ),
        child: Text(
          a.label,
          style: TextStyle(
            fontWeight: FontWeight.w700,
            color: a.primary ? const Color(0xFF101114) : Colors.white,
          ),
        ),
      ),
    );
  }
}

void _after(VoidCallback fn) {
  Future.delayed(const Duration(milliseconds: 260), fn);
}

Future<void> _notice(BuildContext host, String title, String msg) {
  return showTpSheet(
    host,
    title: title,
    child: Text(
      msg,
      textAlign: TextAlign.center,
      style: const TextStyle(color: Color(0xFFC9CBD2), height: 1.4),
    ),
    actions: [
      TpSheetAction('OK', () => Navigator.of(host, rootNavigator: true).pop(),
          primary: true),
    ],
  );
}

/// Layar proses (tidak bisa ditutup) selama [job] berjalan.
Future<void> _runJob(
  BuildContext host,
  String title,
  String sub,
  Future<void> Function(ValueNotifier<String> status) job,
) async {
  final st = ValueNotifier<String>('Memproses...');
  final lock = ValueNotifier<bool>(true);
  showTpSheet(
    host,
    title: title,
    subtitle: sub,
    locked: lock,
    child: Padding(
      padding: const EdgeInsets.symmetric(vertical: 8),
      child: Column(
        children: [
          const SizedBox(
            width: 34,
            height: 34,
            child: CircularProgressIndicator(strokeWidth: 3),
          ),
          const SizedBox(height: 16),
          ValueListenableBuilder<String>(
            valueListenable: st,
            builder: (context, v, _) => Text(
              v,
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
  String? err;
  try {
    await job(st);
  } catch (e) {
    err = '$e';
  }
  lock.value = false;
  if (host.mounted) Navigator.of(host, rootNavigator: true).pop();
  if (err != null && host.mounted) {
    await Future<void>.delayed(const Duration(milliseconds: 260));
    if (host.mounted) await _notice(host, 'Gagal', err);
  }
}

// ===========================================================================
// Menu tahan-item di Pustaka (Putar, Edit, Buat kartu, Kembalikan, dst.)
// Menu Edit yang dulu ada di samping teks "Opsi ..." sekarang ada di sini.
// ===========================================================================

String _tempoText(EditSpec e) {
  final t = e.tempo.toStringAsFixed(1).replaceAll('.', ',');
  if (e.semis.abs() < .01) return '$t×';
  final n = e.semis.round();
  return '$t× · ${n > 0 ? '+' : ''}$n';
}

String _dbText(double v) => '${v > 0 ? '+' : ''}${v.round()} dB';

String _pctText(double v) => '${(v * 100).round()}%';

String _soundSummary(EditSpec e) {
  if (!e.soundChanged) return 'Normal';
  final p = <String>[
    if (e.style != 0) _styles[e.style].name,
    if ((e.tempo - 1).abs() > .001 || e.semis.abs() > .001) _tempoText(e),
    if (e.bass.abs() > .05) 'Bass ${_dbText(e.bass)}',
    if ((e.volume - 1).abs() > .005) 'Vol ${_pctText(e.volume)}',
  ];
  return p.join(' · ');
}

Map<String, TpPage> _editPages(
  BuildContext host,
  LibItem item,
  EditSpec e,
  void Function(LibItem old, LibItem neu) onReplaced, {
  bool live = false,
}) {
  final spec = e;
  final isVideo = item.kind == 'video';
  return {
        'edit': TpPage('Edit', [
          if (live)
            const TpNote(
                'Pilihan langsung diterapkan ke lagu yang sedang diputar. '
                'Tunggu sebentar setelah memilih.')
          else
            TpItem(
              title: 'Pratinjau',
              sub: 'Dengar / lihat hasil edit (12 detik)',
              icon: Icons.play_circle_outline_rounded,
              close: true,
              onTap: () => _previewEdit(item, spec),
            ),
          const TpDivider(),
          if (isVideo)
            TpItem(
              title: 'Video',
              sub: _looks[e.look].name,
              icon: Icons.movie_outlined,
              goto: 'video',
            ),
          TpItem(
            title: 'Suara',
            sub: _soundSummary(e),
            icon: Icons.graphic_eq_rounded,
            goto: 'sound',
          ),
          const TpDivider(),
          TpItem(
            title: 'Simpan perubahan',
            sub: 'Menimpa file ini. Aslinya bisa dikembalikan.',
            icon: Icons.check_circle_outline_rounded,
            close: true,
            onTap: () => _after(() {
              if (host.mounted) _saveEdit(host, item, spec, onReplaced);
            }),
          ),
          TpItem(
            title: 'Atur ulang',
            icon: Icons.restart_alt_rounded,
            onTap: e.resetAll,
          ),
        ]),
        'video': TpPage('Video', [
          for (var i = 0; i < _looks.length; i++)
            TpItem(
              title: _looks[i].name,
              sub: _looks[i].desc,
              checked: e.look == i,
              close: true,
              onTap: () => e.update(look: i),
            ),
        ]),
        'sound': TpPage('Suara', [
          TpItem(
            title: 'Gaya suara',
            sub: _styles[e.style].name,
            icon: Icons.auto_awesome_rounded,
            goto: 'style',
          ),
          TpItem(
            title: 'Tempo dan nada',
            sub: _tempoText(e),
            icon: Icons.speed_rounded,
            goto: 'tempo',
          ),
          TpItem(
            title: 'Bass dan volume',
            sub: '${_dbText(e.bass)} · ${_pctText(e.volume)}',
            icon: Icons.equalizer_rounded,
            goto: 'mix',
          ),
        ]),
        'style': TpPage('Gaya suara', [
          for (var i = 0; i < _styles.length; i++)
            TpItem(
              title: _styles[i].name,
              sub: _styles[i].desc,
              checked: e.style == i,
              close: true,
              onTap: () => e.update(style: i),
            ),
        ]),
        'tempo': TpPage('Tempo dan nada', [
          TpSlide(
            label: 'Tempo',
            valueText: '${e.tempo.toStringAsFixed(2)}×',
            value: (e.tempo - .5) / 1.5,
            onChanged: (n) => e.update(
              tempo: _cl(((.5 + 1.5 * n) / .05).round() * .05, .5, 2.0),
            ),
          ),
          TpSlide(
            label: 'Nada',
            valueText: '${e.semis.round()} semiton',
            value: (e.semis + 12) / 24,
            onChanged: (n) => e.update(semis: (n * 24 - 12).roundToDouble()),
          ),
          const TpDivider(),
          TpItem(
            title: 'Atur ulang',
            icon: Icons.restart_alt_rounded,
            onTap: e.resetTempo,
          ),
        ]),
        'mix': TpPage('Bass dan volume', [
          TpSlide(
            label: 'Bass',
            valueText: _dbText(e.bass),
            value: (e.bass + 10) / 25,
            onChanged: (n) => e.update(bass: (n * 25 - 10).roundToDouble()),
          ),
          TpSlide(
            label: 'Volume',
            valueText: _pctText(e.volume),
            value: e.volume / 2,
            onChanged: (n) => e.update(
              volume: _cl(((n * 2) / .05).round() * .05, 0, 2.0),
            ),
          ),
          const TpNote('Ikut ke pratinjau dan hasil simpan.'),
          const TpDivider(),
          TpItem(
            title: 'Atur ulang',
            icon: Icons.restart_alt_rounded,
            onTap: e.resetMix,
          ),
        ]),
  };
}

/// Menu Edit langsung (dibuka dari pemutar layar penuh).
Future<void> openEditMenu(
  BuildContext host,
  LibItem item,
  Rect anchor, {
  required void Function(LibItem old, LibItem neu) onReplaced,
}) {
  // Dari pemutar: memakai EditSpec milik pemutar, jadi tiap perubahan
  // langsung terdengar dan pilihan tidak hilang saat menu dibuka lagi.
  final spec = _hub.specFor(item);
  return showTpMenu(
    host,
    anchor: anchor,
    listenable: spec,
    pages: () {
      final p = _editPages(host, item, spec, onReplaced, live: true);
      return {...p, 'root': p['edit']!};
    },
  );
}

Future<void> openItemSheet(
  BuildContext host,
  LibItem item,
  Rect anchor, {
  required void Function(LibItem old, LibItem neu) onReplaced,
  required void Function(LibItem item) onSaved,
}) {
  final media = item.kind != 'image';
  final isVideo = item.kind == 'video';
  final spec = EditSpec();

  return showTpMenu(
    host,
    anchor: anchor,
    listenable: spec,
    pages: () {
      final e = spec;
      return {
        'root': TpPage('', [
          TpHeader(
            item.name,
            sub: 'Download/${item.folder}',
            icon: _kindIcon(item.kind),
          ),
          const TpDivider(),
          TpItem(
            title: 'Putar di Toolbox',
            sub: 'Pemutar mini, tidak menutupi layar',
            icon: Icons.play_circle_outline_rounded,
            close: true,
            onTap: () => _after(() {
              _hub.playItem(item);
              _hub.expand();
            }),
          ),
          if (media)
            TpItem(
              title: 'Edit',
              sub: e.changed
                  ? 'Ada perubahan belum disimpan'
                  : (isVideo ? 'Warna video dan suara' : 'Suara'),
              icon: Icons.tune_rounded,
              goto: 'edit',
            ),
          if (item.kind == 'audio')
            TpItem(
              title: 'Buat kartu',
              sub: 'Video kartu bergaya pemutar musik',
              icon: Icons.phone_iphone_rounded,
              close: true,
              onTap: () => _after(() {
                if (host.mounted) {
                  openCardMaker(host, item, onSaved: onSaved);
                }
              }),
            ),
          if (media && _Bk.has(item.uri))
            TpItem(
              title: 'Kembalikan ke asli',
              sub: 'Batalkan hasil edit',
              icon: Icons.history_rounded,
              close: true,
              onTap: () => _after(() {
                if (host.mounted) {
                  restoreOriginal(host, item, onDone: onReplaced);
                }
              }),
            ),
          TpItem(
            title: 'Putar di aplikasi lain',
            sub: 'Pilih aplikasi di HP kamu',
            icon: Icons.open_in_new_rounded,
            close: true,
            onTap: () => _openExternal(item),
          ),
        ]),
        ..._editPages(host, item, e, onReplaced),
      };
    },
  );
}

Future<void> _playInApp(LibItem item) async {
  await _hub.playItem(item);
}

Future<void> _openExternal(LibItem item) async {
  try {
    await _native.invokeMethod<bool>('open', {
      'uri': item.uri,
      'mime': item.mime,
    });
  } catch (e) {
    await _hub.fail('Tidak bisa membuka', '$e');
  }
}

Future<void> _previewEdit(LibItem item, EditSpec spec) async {
  if (!spec.changed) {
    await _hub.fail('Belum ada perubahan', 'Pilih warna atau suara dulu.');
    return;
  }
  final isVideo = item.kind == 'video';
  await _hub.play(
    title: 'Pratinjau',
    video: isVideo,
    source: (st) async {
      st('Memproses (FFmpeg)...');
      final tmp = await getTemporaryDirectory();
      final out = '${tmp.path}/preview-'
          '${DateTime.now().millisecondsSinceEpoch}.${isVideo ? 'mp4' : 'm4a'}';
      await _ffEdit(item, spec, out, preview: true);
      return File(out);
    },
  );
}

/// Mengolah file dengan EditSpec. preview = 12 detik pertama, kecil.
Future<void> _ffEdit(
  LibItem item,
  EditSpec e,
  String out, {
  required bool preview,
  bool live = false,
}) async {
  final src = await _resolveItemFile(item);
  final af = e.audioFilter();
  final look = e.lookFilter();
  final speed = e.speed;
  final fast = preview || live; // video kecil & cepat dirender
  final lim = preview ? <String>['-t', '12'] : <String>[];

  if (item.kind == 'audio') {
    await _ffmpegRun([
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
    if (fast) 'scale=-2:480',
  ];
  final vArgs = vf.isNotEmpty
      ? [
          '-c:v',
          'libx264',
          '-preset',
          'ultrafast',
          '-crf',
          fast ? '30' : '24',
          '-pix_fmt',
          'yuv420p',
        ]
      : ['-c:v', 'copy'];
  final aArgs = af != null
      ? ['-af', af, '-c:a', 'aac', '-b:a', '192k']
      : ['-c:a', 'copy'];
  await _ffmpegRun([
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
  final m = _Meta.of(old.key);
  if (m != null && old.kind != 'image') {
    // hasil edit kehilangan tag: tanam ulang judul, artis dan cover
    src = (await _embedTags(
      File(src),
      title: m['title'] ?? '',
      artist: m['author'] ?? '',
      coverPath: m['cover'] ?? '',
    ))
        .path;
  }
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

bool _editorBusy = false;

/// Hasil edit MENIMPA file aslinya. File asli dicadangkan satu kali (privat)
/// supaya "Kembalikan ke asli" bisa memulihkannya.
Future<void> _saveEdit(
  BuildContext host,
  LibItem item,
  EditSpec spec,
  void Function(LibItem old, LibItem neu) onDone,
) async {
  if (_editorBusy) return;
  if (!spec.changed) {
    await _hub.fail('Belum ada perubahan', 'Buka Edit lalu pilih warna atau suara dulu.');
    return;
  }
  _editorBusy = true;
  final isVideo = item.kind == 'video';
  try {
    await _runJob(host, 'Menyimpan edit', item.name, (st) async {
      File? backup;
      try {
        final tmp = await getTemporaryDirectory();
        final ext = isVideo ? 'mp4' : 'm4a';
        final dot = item.name.lastIndexOf('.');
        final base = dot > 0 ? item.name.substring(0, dot) : item.name;
        final newName = '$base.$ext';
        final out =
            '${tmp.path}/edit-${DateTime.now().millisecondsSinceEpoch}.$ext';

        st.value = 'Memproses (FFmpeg)...';
        await _ffEdit(item, spec, out, preview: false);
        final outFile = File(out);
        if (!await outFile.exists() || await outFile.length() == 0) {
          throw Exception('Hasil edit kosong (FFmpeg tidak menghasilkan file)');
        }

        final hadBackup = _Bk.has(item.uri);
        Map<String, String>? rec;
        if (!hadBackup) {
          st.value = 'Menyimpan cadangan asli...';
          final src = await _resolveItemFile(item);
          final dir = await _Bk.dir();
          backup = await src.copy(
              '${dir.path}/${DateTime.now().millisecondsSinceEpoch}-${item.name}');
          rec = {'file': backup.path, 'name': item.name, 'mime': item.mime};
        }

        st.value = 'Menimpa file...';
        final neu = await _replaceItem(
            item, out, newName, isVideo ? 'video/mp4' : 'audio/mp4');
        if (hadBackup) {
          await _Bk.rekey(item.uri, neu.uri);
        } else {
          await _Bk.put(neu.uri, rec!);
        }
        try {
          await outFile.delete();
        } catch (_) {}
        onDone(item, neu);
      } catch (e) {
        try {
          await backup?.delete();
        } catch (_) {}
        rethrow;
      }
    });
  } finally {
    _editorBusy = false;
  }
}

/// Kembalikan file ke versi asli dari cadangan.
Future<void> restoreOriginal(
  BuildContext host,
  LibItem item, {
  required void Function(LibItem old, LibItem neu) onDone,
}) {
  final rec = _Bk.of(item.uri);
  if (rec == null) return Future.value();
  return showTpSheet(
    host,
    title: 'Kembalikan ke asli?',
    child: const Text(
      'Hasil edit akan diganti dengan file aslinya.',
      textAlign: TextAlign.center,
      style: TextStyle(color: Color(0xFFC9CBD2), height: 1.4),
    ),
    actions: [
      TpSheetAction(
        'Batal',
        () => Navigator.of(host, rootNavigator: true).pop(),
      ),
      TpSheetAction('Kembalikan', () {
        Navigator.of(host, rootNavigator: true).pop();
        _after(() async {
          if (!host.mounted) return;
          await _runJob(host, 'Mengembalikan', item.name, (st) async {
            final bf = File(rec['file']!);
            if (!await bf.exists()) {
              await _Bk.drop(item.uri);
              throw Exception(
                  'File asli tidak ditemukan lagi, jadi tidak bisa dikembalikan.');
            }
            final neu = await _replaceItem(
              item,
              bf.path,
              rec['name'] ?? item.name,
              rec['mime'] ?? item.mime,
            );
            await _Bk.drop(item.uri);
            onDone(item, neu);
          });
        });
      }, primary: true),
    ],
  );
}

// ===========================================================================
// Halaman
// ===========================================================================

// ===========================================================================
// Daftar semua tool + halaman Beranda (5 tool favorit) + halaman Cari
// ===========================================================================

class ToolDef {
  const ToolDef(
    this.id,
    this.name,
    this.desc,
    this.icon,
    this.category, {
    this.soon = false,
    this.keywords = '',
  });
  final String id;
  final String name;
  final String desc;
  final IconData icon;
  final String category;
  final bool soon;
  final String keywords;
}

/// Hanya 5 tool ini yang tampil di Beranda. Sisanya ada di halaman Cari.
const _pinned = <String>['tiktok', 'youtube', 'instagram', 'threads', 'telegram'];

const _tools = <ToolDef>[
  ToolDef('tiktok', 'TikTok', 'Video, musik, cover + musik',
      Icons.music_note_rounded, 'Downloader',
      keywords: 'unduh download video musik kartu'),
  ToolDef('youtube', 'YouTube', 'Video dan audio', Icons.play_arrow_rounded,
      'Downloader',
      keywords: 'unduh download video audio mp3'),
  ToolDef('instagram', 'Instagram', 'Video dan audio dari post / reel',
      Icons.camera_alt_rounded, 'Downloader',
      keywords: 'unduh download reel story'),
  ToolDef('threads', 'Threads', 'Video, audio, dan foto',
      Icons.alternate_email_rounded, 'Downloader',
      keywords: 'unduh download'),
  ToolDef('telegram', 'Telegram', 'Media dari channel publik',
      Icons.send_rounded, 'Downloader',
      keywords: 'unduh download channel'),
  ToolDef('img-edit', 'Edit Gambar', 'Potong, filter, ubah ukuran',
      Icons.image_rounded, 'Gambar',
      soon: true, keywords: 'foto crop resize'),
  ToolDef('img-bg', 'Hapus Latar', 'Pisahkan objek dari latar',
      Icons.auto_fix_high_rounded, 'Gambar',
      soon: true, keywords: 'background remove png'),
  ToolDef('vid-trim', 'Potong Video', 'Potong dan gabungkan klip',
      Icons.content_cut_rounded, 'Video',
      soon: true, keywords: 'trim cut merge'),
  ToolDef('vid-small', 'Kompres Video', 'Perkecil ukuran file',
      Icons.compress_rounded, 'Video',
      soon: true, keywords: 'compress ukuran'),
  ToolDef('vid-gif', 'Video ke GIF', 'Ubah klip menjadi GIF',
      Icons.gif_rounded, 'Video',
      soon: true, keywords: 'gif animasi'),
  ToolDef('aud-conv', 'Konversi Audio', 'mp3, m4a, wav, ogg',
      Icons.swap_horiz_rounded, 'Suara',
      soon: true, keywords: 'convert mp3 wav'),
  ToolDef('aud-cut', 'Potong Audio', 'Ambil bagian lagu favorit',
      Icons.graphic_eq_rounded, 'Suara',
      soon: true, keywords: 'ringtone trim'),
  ToolDef('qr', 'Pembuat QR', 'Buat kode QR dari teks atau link',
      Icons.qr_code_2_rounded, 'Utilitas',
      soon: true, keywords: 'qr code barcode'),
  ToolDef('file-zip', 'Zip & Unzip', 'Kompres dan ekstrak berkas',
      Icons.folder_zip_rounded, 'Utilitas',
      soon: true, keywords: 'zip rar arsip'),
];

class HomePage extends StatefulWidget {
  const HomePage({
    super.key,
    required this.items,
    required this.onSaved,
    required this.onOpen,
  });
  final List<LibItem> items;
  final void Function(LibItem item) onSaved;
  final void Function(LibItem item, Rect anchor) onOpen;

  @override
  State<HomePage> createState() => _HomePageState();
}

class _HomePageState extends State<HomePage> {
  final Map<String, GlobalKey<_MediaCardState>> _keys = {
    for (final s in _sites) s.id: GlobalKey<_MediaCardState>(),
  };

  List<SiteDef> get _pinnedSites => [
        for (final id in _pinned)
          for (final s in _sites)
            if (s.id == id) s,
      ];

  /// Buka satu kartu downloader (yang lain menutup) lalu gulir ke sana.
  void openTool(String id) {
    for (final e in _keys.entries) {
      if (e.key != id) e.value.currentState?.collapse();
    }
    _keys[id]?.currentState?.expand();
    Future.delayed(const Duration(milliseconds: 200), () {
      final c = _keys[id]?.currentContext;
      if (mounted && c != null) {
        Scrollable.ensureVisible(
          c,
          alignment: .1,
          duration: const Duration(milliseconds: 500),
          curve: Curves.easeOutCubic,
        );
      }
    });
  }

  Widget _tiles() {
    final sites = _pinnedSites;
    final rows = <Widget>[];
    for (var i = 0; i < sites.length; i += 2) {
      final a = sites[i];
      final b = i + 1 < sites.length ? sites[i + 1] : null;
      rows.add(
        Padding(
          padding: EdgeInsets.only(top: i == 0 ? 0 : 10),
          child: Row(
            children: [
              Expanded(
                child: _ToolTile(
                  icon: a.icon,
                  label: a.name,
                  onTap: () => openTool(a.id),
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: b == null
                    ? const SizedBox.shrink()
                    : _ToolTile(
                        icon: b.icon,
                        label: b.name,
                        onTap: () => openTool(b.id),
                      ),
              ),
            ],
          ),
        ),
      );
    }
    return Column(children: rows);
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
    final sites = _pinnedSites;

    return ListView(
      primary: false,
      padding: _pagePadding(context),
      children: [
        TpAppear(child: _Title(_greeting())),
        const TpAppear(
          delay: 50,
          child: Padding(
            padding: EdgeInsets.fromLTRB(4, 0, 0, 10),
            child: Text(
              'Sering dipakai',
              style: TextStyle(fontSize: 15, color: _muted, fontWeight: FontWeight.w700),
            ),
          ),
        ),
        TpAppear(delay: 90, child: _tiles()),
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
        for (var i = 0; i < sites.length; i++)
          TpAppear(
            delay: 260 + i * 50,
            child: MediaCard(
              key: _keys[sites[i].id],
              site: sites[i],
              onSaved: widget.onSaved,
            ),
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
                    return TpItemTap(
                      onMenu: (r) => widget.onOpen(it, r),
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
  });
  final IconData icon;
  final String label;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    return TpPressable(
      onTap: onTap,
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
    );
  }
}

// ---------------------------------------------------------------- Cari

class SearchPage extends StatefulWidget {
  const SearchPage({super.key, required this.onOpenTool});
  final void Function(String id) onOpenTool;

  @override
  State<SearchPage> createState() => _SearchPageState();
}

class _SearchPageState extends State<SearchPage> {
  String _q = '';
  String _cat = 'Semua';

  static final List<String> _cats = [
    'Semua',
    ...{for (final t in _tools) t.category},
  ];

  Widget _chips() {
    return SizedBox(
      height: 42,
      child: ListView.separated(
        scrollDirection: Axis.horizontal,
        itemCount: _cats.length,
        separatorBuilder: (_, __) => const SizedBox(width: 8),
        itemBuilder: (_, i) {
          final c = _cats[i];
          final sel = c == _cat;
          return TpPressable(
            onTap: () {
              HapticFeedback.selectionClick();
              setState(() => _cat = c);
            },
            child: AnimatedContainer(
              duration: const Duration(milliseconds: 260),
              curve: Curves.easeOutCubic,
              padding: const EdgeInsets.symmetric(horizontal: 18),
              alignment: Alignment.center,
              decoration: BoxDecoration(
                color: sel ? Colors.white : _w(.08),
                borderRadius: BorderRadius.circular(21),
                border: Border.all(color: sel ? Colors.white : _w(.14)),
              ),
              child: AnimatedDefaultTextStyle(
                duration: const Duration(milliseconds: 260),
                style: TextStyle(
                  fontSize: 14.5,
                  fontWeight: FontWeight.w700,
                  color: sel ? Colors.black : Colors.white,
                ),
                child: Text(c),
              ),
            ),
          );
        },
      ),
    );
  }

  Widget _grid(List<ToolDef> list) {
    return LayoutBuilder(
      builder: (context, cons) {
        final w = (cons.maxWidth - 10) / 2;
        return Wrap(
          spacing: 10,
          runSpacing: 10,
          children: [
            for (var i = 0; i < list.length; i++)
              SizedBox(
                key: ValueKey(list[i].id),
                width: w,
                child: TpAppear(
                  delay: 40 * (i % 6),
                  child: _ToolCard(
                    tool: list[i],
                    onTap: () => widget.onOpenTool(list[i].id),
                  ),
                ),
              ),
          ],
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final q = _q.toLowerCase().trim();
    final list = _tools
        .where((t) =>
            (_cat == 'Semua' || t.category == _cat) &&
            (q.isEmpty ||
                '${t.name} ${t.desc} ${t.keywords} ${t.category}'
                    .toLowerCase()
                    .contains(q)))
        .toList();
    final grouped = q.isEmpty && _cat == 'Semua';

    return ListView(
      primary: false,
      padding: _pagePadding(context),
      children: [
        const TpAppear(child: _Title('Cari')),
        TpAppear(
          delay: 50,
          child: Padding(
            padding: const EdgeInsets.only(left: 4, bottom: 14),
            child: Text(
              '${_tools.length} tool · Beranda hanya menampilkan ${_pinned.length} yang sering dipakai',
              style: const TextStyle(color: _muted, fontSize: 13.5),
            ),
          ),
        ),
        TpAppear(
          delay: 90,
          child: TextField(
            onChanged: (v) => setState(() => _q = v),
            decoration: _fieldDeco('Cari tool, mis. "video" atau "qr"',
                icon: Icons.search_rounded),
          ),
        ),
        const SizedBox(height: 14),
        TpAppear(delay: 130, child: _chips()),
        const SizedBox(height: 18),
        if (list.isEmpty)
          const TpAppear(
            child: _Card(
              child: Row(
                children: [
                  Icon(Icons.search_off_rounded, color: _muted),
                  SizedBox(width: 12),
                  Expanded(
                    child: Text('Tidak ada tool yang cocok.',
                        style: TextStyle(color: _muted)),
                  ),
                ],
              ),
            ),
          )
        else if (grouped)
          for (final cat in _cats.skip(1)) ...[
            Padding(
              padding: const EdgeInsets.fromLTRB(4, 4, 0, 10),
              child: Text(
                cat,
                style: const TextStyle(
                    fontSize: 20, fontWeight: FontWeight.w800),
              ),
            ),
            _grid([for (final t in list) if (t.category == cat) t]),
            const SizedBox(height: 18),
          ]
        else
          _grid(list),
      ],
    );
  }
}

class _ToolCard extends StatelessWidget {
  const _ToolCard({required this.tool, required this.onTap});
  final ToolDef tool;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final pinned = _pinned.contains(tool.id);
    return Opacity(
      opacity: tool.soon ? .55 : 1,
      child: TpPressable(
        onTap: tool.soon ? null : onTap,
        child: CustomPaint(
          foregroundPainter: _EdgePainter(26, 0),
          child: ClipRRect(
            borderRadius: BorderRadius.circular(26),
            child: Container(
              color: _cardColor,
              padding: const EdgeInsets.all(14),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Container(
                        width: 46,
                        height: 46,
                        decoration: BoxDecoration(
                          color: _w(.09),
                          borderRadius: BorderRadius.circular(15),
                        ),
                        child: Icon(tool.icon, size: 25),
                      ),
                      const Spacer(),
                      if (pinned)
                        const Icon(Icons.push_pin_rounded,
                            size: 16, color: _muted),
                    ],
                  ),
                  const SizedBox(height: 14),
                  Text(
                    tool.name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                        fontSize: 16, fontWeight: FontWeight.w800),
                  ),
                  const SizedBox(height: 3),
                  Text(
                    tool.desc,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                        fontSize: 12.5, color: _muted, height: 1.25),
                  ),
                  const SizedBox(height: 12),
                  Container(
                    padding:
                        const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                    decoration: BoxDecoration(
                      color: _w(tool.soon ? .06 : .12),
                      borderRadius: BorderRadius.circular(12),
                    ),
                    child: Text(
                      tool.soon ? 'Segera hadir' : 'Buka',
                      style: const TextStyle(
                          fontSize: 12, fontWeight: FontWeight.w700),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class LibraryPage extends StatelessWidget {
  const LibraryPage({
    super.key,
    required this.items,
    required this.onOpen,
    required this.onRefresh,
  });
  final List<LibItem> items;
  final void Function(LibItem item, Rect anchor) onOpen;
  final Future<void> Function() onRefresh;

  @override
  Widget build(BuildContext context) {
    return ListView(
      primary: false,
      padding: _pagePadding(context),
      children: [
        TpAppear(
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
        ),
        const TpAppear(
          delay: 60,
          child: Padding(
            padding: EdgeInsets.only(bottom: 12),
            child: Text(
              'Isi folder Download/Toolpack. Ketuk atau tahan item untuk membuka menu.',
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
            TpItemTap(
              onMenu: (r) => onOpen(items[i], r),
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
                  title: Text('Toolbox v1.7 (Flutter native)'),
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
// Situs: definisi + pengambil media (extractor)
// ===========================================================================

typedef Fetcher = Future<File> Function(
    String name, void Function(double) onProgress);

class MediaInfo {
  MediaInfo({
    required this.id,
    required this.title,
    required this.author,
    required this.cover,
    this.video,
    this.videoWm,
    this.audio,
    this.audioExt = 'm4a',
    this.image,
    this.track = '',
    this.artist = '',
    this.avatar = '',
  });
  final String id;
  final String title;
  final String author;
  final String cover;
  final Fetcher? video; // video (sudah ada suara)
  final Fetcher? videoWm; // video dengan watermark situs (TikTok)
  final Fetcher? audio; // sumber audio terpisah
  final String audioExt; // ekstensi audio bila tanpa edit
  final Fetcher? image; // foto
  final String track; // judul lagu (untuk kartu)
  final String artist; // nama artis (untuk kartu)
  final String avatar; // foto profil pembuat (jadi cover)
}

enum Kind { video, audio, customAudio, photo }

class SiteDef {
  const SiteDef({
    required this.id,
    required this.name,
    required this.desc,
    required this.icon,
    required this.hint,
    required this.extract,
    this.audioLabel = 'Audio',
    this.tiktok = false,
  });
  final String id;
  final String name;
  final String desc;
  final IconData icon;
  final String hint;
  final String audioLabel;
  final bool tiktok;
  final Future<MediaInfo> Function(String url) extract;

  List<Kind> kinds(MediaInfo m) => [
        if (m.video != null) Kind.video,
        if (m.audio != null || m.video != null) Kind.audio,
        if (m.audio != null || m.video != null) Kind.customAudio,
        if (m.image != null && m.video == null) Kind.photo,
      ];

  String label(Kind k) {
    switch (k) {
      case Kind.video:
        return 'Video';
      case Kind.audio:
        return audioLabel;
      case Kind.customAudio:
        return 'Custom + Musik';
      case Kind.photo:
        return 'Foto';
    }
  }
}

final _sites = <SiteDef>[
  SiteDef(
    id: 'tiktok',
    name: 'TikTok',
    desc: 'Video, musik, custom + musik',
    icon: Icons.music_note_rounded,
    hint: 'Tempel link TikTok di sini',
    audioLabel: 'Musik',
    tiktok: true,
    extract: _chain([_extractTikTok, _extractViaApi]),
  ),
  SiteDef(
    id: 'youtube',
    name: 'YouTube',
    desc: 'Video dan audio',
    icon: Icons.play_arrow_rounded,
    hint: 'Tempel link YouTube di sini',
    extract: _chain([_extractYoutubeHybrid, _extractYoutube]),
  ),
  SiteDef(
    id: 'instagram',
    name: 'Instagram',
    desc: 'Video dan audio dari post / reel publik',
    icon: Icons.camera_alt_rounded,
    hint: 'Tempel link post atau reel Instagram',
    extract: _chainPreferMedia([_extractViaApi, _extractInstagram]),
  ),
  SiteDef(
    id: 'threads',
    name: 'Threads',
    desc: 'Video, audio, dan foto dari post publik',
    icon: Icons.alternate_email_rounded,
    hint: 'Tempel link post Threads',
    extract: _chainPreferMedia([_extractViaApi, _extractThreads]),
  ),
  SiteDef(
    id: 'telegram',
    name: 'Telegram',
    desc: 'Media dari channel publik',
    icon: Icons.send_rounded,
    hint: 'Tempel link t.me/channel/123',
    extract: _extractTelegram,
  ),
];

const _ua = <String, String>{
  'User-Agent':
      'Mozilla/5.0 (Linux; Android 14) AppleWebKit/537.36 (KHTML, like Gecko) '
          'Chrome/124.0 Mobile Safari/537.36',
  'Accept-Language': 'id,en;q=0.8',
};

const _fbUa = <String, String>{
  'User-Agent':
      'facebookexternalhit/1.1 (+http://www.facebook.com/externalhit_uatext.php)',
  'Accept-Language': 'en',
};

String _unesc(String s) => s
    .replaceAll('&amp;', '&')
    .replaceAll('&quot;', '"')
    .replaceAll('&#39;', "'")
    .replaceAll('&#064;', '@')
    .replaceAll('&lt;', '<')
    .replaceAll('&gt;', '>')
    .replaceAll(r'\/', '/')
    .replaceAll(r'\u0026', '&');

String _safe(String s) {
  final t = s.replaceAll(RegExp(r'[^A-Za-z0-9_-]'), '_');
  return t.length > 40 ? t.substring(0, 40) : t;
}

Future<String> _getText(String url, {Map<String, String>? headers}) async {
  final r = await http
      .get(Uri.parse(url), headers: headers ?? _ua)
      .timeout(const Duration(seconds: 20));
  if (r.statusCode != 200) throw Exception('HTTP ${r.statusCode}');
  return r.body;
}

/// Unduh URL ke file sementara, dengan laporan progres 0..1.
Future<File> _httpFetch(
  String url,
  String name,
  void Function(double) onProgress, {
  Map<String, String>? headers,
}) async {
  if (url.isEmpty) throw Exception('Link media kosong');
  final client = http.Client();
  try {
    final req = http.Request('GET', Uri.parse(url));
    (headers ?? _ua).forEach((k, v) => req.headers[k] = v);
    final res = await client.send(req).timeout(const Duration(seconds: 30));
    if (res.statusCode != 200) throw Exception('HTTP ${res.statusCode}');
    final dir = await getTemporaryDirectory();
    final f = File('${dir.path}/$name');
    final sink = f.openWrite();
    final total = res.contentLength ?? 0;
    var got = 0;
    await for (final chunk in res.stream) {
      sink.add(chunk);
      got += chunk.length;
      if (total > 0) onProgress(got / total);
    }
    await sink.close();
    return f;
  } finally {
    client.close();
  }
}

Future<void> _ffmpegRun(List<String> args) async {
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

// ------------------------------------------------------------------ TikTok

// ---------------------------------------------------------------------------
// API Rizkyrohan (AIO downloader). Key dipasang lewat --dart-define
// (GitHub Secret RIZKY_API_KEY), tidak ditulis di kode.
// ---------------------------------------------------------------------------
const String _rizkyKey = String.fromEnvironment('RIZKY_API_KEY');
const String _rizkyBase = 'https://rizkyrohan.ai.id';

class _ApiMedia {
  String? video;
  String? audio;
  final List<String> images = [];
  String thumb = '';
  int vScore = 0;
}

bool _kHas(String k, List<String> a) => a.any(k.contains);

/// Telusuri JSON hasil API dan kelompokkan link: video / audio / foto / cover.
void _apiWalk(dynamic n, String key, _ApiMedia m) {
  if (n is Map) {
    n.forEach((k, v) => _apiWalk(v, '$k'.toLowerCase(), m));
  } else if (n is List) {
    for (final e in n) {
      _apiWalk(e, key, m);
    }
  } else if (n is String && n.startsWith('http')) {
    final low = n.toLowerCase();
    if (_kHas(key, ['thumb', 'cover', 'avatar', 'profile', 'poster', 'preview'])) {
      if (m.thumb.isEmpty) m.thumb = n;
      return;
    }
    if (_kHas(key, ['audio', 'music', 'mp3', 'sound'])) {
      m.audio ??= n;
      return;
    }
    final looksVideo = RegExp(r'\.(mp4|m4v|mov|webm|m3u8)(\?|$)').hasMatch(low) ||
        _kHas(key, ['video', 'mp4']);
    if (!looksVideo &&
        (_kHas(key, ['image', 'photo', 'pic', 'slide']) ||
            RegExp(r'\.(jpe?g|png|webp)(\?|$)').hasMatch(low))) {
      m.images.add(n);
      return;
    }
    if (RegExp(r'\.(mp3|m4a|aac|opus|ogg)(\?|$)').hasMatch(low)) {
      m.audio ??= n;
      return;
    }
    // lewati versi ber-watermark
    if (_kHas(key, ['wm', 'watermark']) &&
        !_kHas(key, ['nowm', 'no_wm', 'nowatermark'])) {
      return;
    }
    final score = _kHas(key, ['hd', 'nowm', 'no_wm', 'nowatermark']) ? 2 : 1;
    if (score > m.vScore) {
      m.video = n;
      m.vScore = score;
    }
  }
}

String _apiStr(dynamic res, List<String> keys) {
  if (res is! Map) return '';
  for (final k in keys) {
    final v = res[k];
    if (v is String && v.trim().isNotEmpty) return v.trim();
    if (v is Map) {
      for (final kk in ['nickname', 'name', 'username', 'unique_id']) {
        final x = v[kk];
        if (x is String && x.trim().isNotEmpty) return x.trim();
      }
    }
  }
  return '';
}

String _idFromUrl(String url) {
  final m = RegExp(
          r'(?:youtu\.be/|v=|/shorts/|/video/|/reel/|/reels/|/p/|/post/|/tv/)([A-Za-z0-9_-]{5,})')
      .firstMatch(url);
  if (m != null) return m.group(1)!;
  return DateTime.now().millisecondsSinceEpoch.toString();
}

/// Ubah entitas HTML (&#xab; &amp; dst) menjadi karakter biasa.
String _htmlUnesc(String s) {
  String code(int? c) =>
      (c == null || c < 0 || c > 0x10FFFF) ? '' : String.fromCharCode(c);
  var t = s.replaceAllMapped(RegExp(r'&#[xX]([0-9a-fA-F]+);'),
      (m) => code(int.tryParse(m.group(1)!, radix: 16)));
  t = t.replaceAllMapped(
      RegExp(r'&#(\d+);'), (m) => code(int.tryParse(m.group(1)!)));
  return t
      .replaceAll('&nbsp;', ' ')
      .replaceAll('&quot;', '"')
      .replaceAll('&apos;', "'")
      .replaceAll('&lt;', '<')
      .replaceAll('&gt;', '>')
      .replaceAll('&amp;', '&');
}

/// Seperti _chain, tetapi mengutamakan hasil yang punya video/audio: hasil
/// yang hanya berisi foto disimpan sebagai cadangan dan baru dipakai bila
/// tidak ada cara lain yang memberi video.
Future<MediaInfo> Function(String) _chainPreferMedia(
    List<Future<MediaInfo> Function(String)> fns) {
  return (url) async {
    final errs = <String>[];
    MediaInfo? photo;
    for (final f in fns) {
      try {
        final i = await f(url);
        if (i.video != null || i.audio != null) return i;
        photo ??= i;
      } catch (e) {
        errs.add('$e'.replaceFirst('Exception: ', ''));
      }
    }
    if (photo != null) return photo;
    throw Exception(errs.join('  •  '));
  };
}

Future<MediaInfo> _extractViaApi(String url) async {
  if (_rizkyKey.isEmpty) throw Exception('API key belum dipasang');
  final errs = <String>[];
  MediaInfo? photoOnly;
  final isIg = url.contains('instagram.com');
  // 'instagram' = endpoint khusus Instagram (nama tebakan; dilewati bila 404)
  for (final ep in [if (isIg) 'instagram', 'aiov3', 'aiov2', 'aio']) {
    try {
      final r = await http
          .get(Uri.parse('$_rizkyBase/api/$ep').replace(
              queryParameters: {'key': _rizkyKey, 'url': url}))
          .timeout(const Duration(seconds: 60));
      final j = jsonDecode(r.body);
      if (j is! Map) {
        errs.add('$ep: respons tidak dikenal');
        continue;
      }
      final ok = j['status'] == true || j['status'] == 'true' || j['status'] == 200;
      if (!ok) {
        errs.add('$ep: ${j['message'] ?? j['msg'] ?? j['error'] ?? 'gagal'}');
        continue;
      }
      final res = j['result'] ?? j['data'] ?? j;
      final m = _ApiMedia();
      _apiWalk(res, '', m);
      final type = (res is Map ? '${res['type'] ?? ''}' : '').toLowerCase();
      if (type == 'audio' && m.audio == null && m.video != null) {
        m.audio = m.video;
        m.video = null;
      }
      if ((type == 'image' || type == 'photo') &&
          m.images.isEmpty &&
          m.video != null) {
        m.images.add(m.video!);
        m.video = null;
      }
      if (m.video == null && m.audio == null && m.images.isEmpty) {
        errs.add('$ep: tidak ada media');
        continue;
      }
      // Reel / video harus berisi video: bila endpoint ini hanya memberi foto,
      // coba endpoint berikutnya (jangan berhenti di foto).
      final isYt = RegExp(r'youtu\.?be').hasMatch(url);
      final needVideo = isYt ||
          RegExp(r'instagram\.com/(?:[^/]+/)?(?:reels?|tv)/').hasMatch(url) ||
          RegExp(r'tiktok\.com/.*/video/').hasMatch(url);
      if (needVideo && m.video == null && !(isYt && m.audio != null)) {
        final keys = res is Map ? res.keys.take(8).join(',') : '${res.runtimeType}';
        errs.add('$ep: tidak ada video (kunci: $keys; foto: ${m.images.length})');
        continue;
      }
      final title =
          _htmlUnesc(_apiStr(res, ['title', 'caption', 'desc', 'description']));
      final author = _htmlUnesc(_apiStr(
          res, ['author', 'username', 'nickname', 'uploader', 'owner', 'channel']));
      final thumb = _apiStr(res, ['thumbnail', 'cover', 'thumb']).isNotEmpty
          ? _apiStr(res, ['thumbnail', 'cover', 'thumb'])
          : m.thumb;
      final video = m.video;
      final audio = m.audio;
      final image = m.images.isNotEmpty ? m.images.first : null;
      final shownTitle = title.isNotEmpty ? title : 'Media ${_idFromUrl(url)}';
      final info = MediaInfo(
        id: _idFromUrl(url),
        title: shownTitle,
        author: author,
        cover: thumb.isNotEmpty ? thumb : (image ?? ''),
        video: video == null ? null : (n, p) => _httpFetch(video, n, p),
        audio: audio == null
            ? null
            : (n, p) async {
                // ubah ke m4a supaya tag + cover bisa ditanam
                final src = await _httpFetch(audio, '$n.src', (x) => p(x * .8));
                final out = File('${src.path}.m4a');
                await _ffmpegRun(
                    ['-y', '-i', src.path, '-vn', '-c:a', 'aac', '-b:a', '192k', out.path]);
                p(1);
                return out;
              },
        audioExt: 'm4a',
        image: image == null ? null : (n, p) => _httpFetch(image, n, p),
        track: shownTitle,
        artist: author,
      );
      // hanya foto: simpan sebagai cadangan, coba endpoint lain untuk video
      if (video == null && audio == null && image != null) {
        photoOnly ??= info;
        errs.add('$ep: hanya foto (kunci: ${res is Map ? res.keys.take(8).join(',') : '-'})');
        continue;
      }
      return info;
    } catch (e) {
      errs.add('$ep: $e');
    }
  }
  if (photoOnly != null) return photoOnly;
  throw Exception('API: ${errs.join(' | ')}');
}

/// Coba beberapa cara berurutan; pesan error semuanya digabung.
Future<MediaInfo> Function(String) _chain(
    List<Future<MediaInfo> Function(String)> fns) {
  return (url) async {
    final errs = <String>[];
    for (final f in fns) {
      try {
        return await f(url);
      } catch (e) {
        errs.add('$e'.replaceFirst('Exception: ', ''));
      }
    }
    throw Exception(errs.join('  •  '));
  };
}

/// YouTube: video dari API, tetapi suara diambil dari stream audio saja
/// (kecil dan cepat). Bila gagal, suara diekstrak dari video API.
Future<MediaInfo> _extractYoutubeHybrid(String url) async {
  final api = await _extractViaApi(url);
  final vid = _idFromUrl(url);
  final apiVideo = api.video;
  return MediaInfo(
    id: api.id,
    title: api.title,
    author: api.author,
    cover: api.cover,
    video: apiVideo,
    audio: (n, p) async {
      try {
        return await _ytGetAudio(vid, n, p).timeout(const Duration(seconds: 60));
      } catch (_) {
        if (apiVideo == null) rethrow;
        final src = await apiVideo('$n.v', (x) => p(x * .85));
        final out = File('${src.path}.m4a');
        await _ffmpegRun(
            ['-y', '-i', src.path, '-vn', '-c:a', 'aac', '-b:a', '192k', out.path]);
        p(1);
        return out;
      }
    },
    audioExt: 'm4a',
    image: api.image,
    track: api.track,
    artist: api.artist,
    avatar: api.avatar,
  );
}

Future<MediaInfo> _extractTikTok(String url) async {
  Map<String, dynamic>? j;
  Object? last;
  // layanan ini membatasi 1 permintaan/detik: ulangi bila kena batas / gagal
  for (var i = 0; i < 3; i++) {
    try {
      final r = await http
          .get(Uri.parse(
              'https://www.tikwm.com/api/?hd=1&url=${Uri.encodeComponent(url)}'))
          .timeout(const Duration(seconds: 25));
      final x = jsonDecode(r.body) as Map<String, dynamic>;
      if (x['code'] == 0 && x['data'] is Map) {
        j = x;
        break;
      }
      last = (x['msg'] ?? 'Link tidak valid').toString();
      if (!last.toString().toLowerCase().contains('limit')) break;
    } catch (e) {
      last = e;
    }
    await Future<void>.delayed(Duration(milliseconds: 1500 + i * 1000));
  }
  if (j == null) throw Exception('TikTok: ${last ?? 'gagal'}');
  final d = j['data'] as Map<String, dynamic>;
  String abs(Object? u) {
    final s = (u ?? '').toString();
    return s.startsWith('/') ? 'https://www.tikwm.com$s' : s;
  }

  final id = (d['id'] ?? DateTime.now().millisecondsSinceEpoch).toString();
  final author = ((d['author'] as Map<String, dynamic>?)?['unique_id'] ?? '')
      .toString();
  final play = abs(d['hdplay'] ?? d['play']);
  final wm = abs(d['wmplay']);
  final music = abs(d['music']);
  final mi = d['music_info'] as Map<String, dynamic>?;
  return MediaInfo(
    id: id,
    title: (d['title'] ?? '').toString(),
    author: author,
    cover: abs(d['cover']),
    video: play.isEmpty ? null : (n, p) => _httpFetch(play, n, p),
    videoWm: wm.isEmpty ? null : (n, p) => _httpFetch(wm, n, p),
    audio: music.isEmpty ? null : (n, p) => _httpFetch(music, n, p),
    audioExt: 'mp3',
    track: (mi?['title'] ?? '').toString(),
    artist: (mi?['author'] ?? '').toString(),
    avatar: abs((d['author'] as Map<String, dynamic>?)?['avatar']),
  );
}

// ----------------------------------------------------------------- YouTube

Future<File> _ytDownload(
  StreamInfo info,
  String name,
  void Function(double) onProgress,
) async {
  final yt = YoutubeExplode();
  try {
    final dir = await getTemporaryDirectory();
    final f = File('${dir.path}/$name');
    final sink = f.openWrite();
    final total = info.size.totalBytes;
    var got = 0;
    try {
      await for (final chunk in yt.videos.streams.get(info)) {
        sink.add(chunk);
        got += chunk.length;
        if (total > 0) onProgress(got / total);
      }
    } finally {
      await sink.close();
    }
    if (await f.length() == 0) throw Exception('Unduhan kosong');
    return f;
  } finally {
    yt.close();
  }
}

// YouTube sering menolak satu jenis klien (403 / "login" / stream kosong),
// jadi dicoba beberapa klien berurutan sampai ada yang berhasil.
final List<List<YoutubeApiClient>?> _ytClientSets = [
  null, // bawaan pustaka
  [YoutubeApiClient.ios],
  [YoutubeApiClient.androidVr],
  [YoutubeApiClient.tv],
];

Future<StreamManifest> _ytManifest(
    YoutubeExplode yt, String id, List<YoutubeApiClient>? clients) {
  final f = clients == null
      ? yt.videos.streams.getManifest(id)
      : yt.videos.streams.getManifest(id, ytClients: clients);
  return f.timeout(const Duration(seconds: 12));
}

AudioOnlyStreamInfo? _ytBestAudio(StreamManifest m) {
  AudioOnlyStreamInfo? aud;
  // utamakan m4a/AAC agar tidak perlu dikonversi
  for (final a in m.audioOnly) {
    if (a.container.name != 'mp4') continue;
    if (aud == null || a.bitrate.bitsPerSecond > aud.bitrate.bitsPerSecond) {
      aud = a;
    }
  }
  if (aud != null) return aud;
  for (final a in m.audioOnly) {
    if (aud == null || a.bitrate.bitsPerSecond > aud.bitrate.bitsPerSecond) {
      aud = a;
    }
  }
  return aud;
}

Future<File> _ytGetAudio(
    String vid, String name, void Function(double) p) async {
  Object? last;
  for (final cl in _ytClientSets) {
    final yt = YoutubeExplode();
    try {
      final man = await _ytManifest(yt, vid, cl);
      final a = _ytBestAudio(man);
      if (a == null) continue;
      final f = await _ytDownload(a, name, p);
      if (a.container.name == 'mp4') return f;
      final out = File('${f.path}.m4a');
      await _ffmpegRun(
          ['-y', '-i', f.path, '-vn', '-c:a', 'aac', '-b:a', '192k', out.path]);
      return out;
    } catch (e) {
      last = e;
    } finally {
      yt.close();
    }
  }
  throw Exception('YouTube menolak unduhan suara: ${last ?? 'tidak ada stream'}');
}

Future<File> _ytGetVideo(
    String vid, String name, void Function(double) p) async {
  Object? last;
  for (final cl in _ytClientSets) {
    final yt = YoutubeExplode();
    try {
      final man = await _ytManifest(yt, vid, cl);
      final a = _ytBestAudio(man);
      // video-only mp4 resolusi tertinggi (digabung dengan audio via FFmpeg)
      VideoOnlyStreamInfo? vo;
      for (final s in man.videoOnly) {
        if (s.container.name != 'mp4') continue;
        if (vo == null ||
            s.videoResolution.height > vo.videoResolution.height) {
          vo = s;
        }
      }
      if (vo != null && a != null) {
        final tmp = await getTemporaryDirectory();
        final vf = await _ytDownload(vo, '$name.v', (x) => p(x * .75));
        final af = await _ytDownload(a, '$name.a', (x) => p(.75 + x * .2));
        final out = File('${tmp.path}/$name');
        await _ffmpegRun([
          '-y',
          '-i',
          vf.path,
          '-i',
          af.path,
          '-c:v',
          'copy',
          '-c:a',
          a.container.name == 'mp4' ? 'copy' : 'aac',
          '-movflags',
          '+faststart',
          out.path,
        ]);
        return out;
      }
      // cadangan: stream gabungan (maks. 360p)
      MuxedStreamInfo? mx;
      for (final s in man.muxed) {
        if (mx == null ||
            s.videoResolution.height > mx.videoResolution.height) {
          mx = s;
        }
      }
      if (mx != null) return await _ytDownload(mx, name, p);
    } catch (e) {
      last = e;
    } finally {
      yt.close();
    }
  }
  throw Exception('YouTube menolak unduhan video: ${last ?? 'tidak ada stream'}');
}

Future<MediaInfo> _extractYoutube(String url) async {
  final yt = YoutubeExplode();
  try {
    final v = await yt.videos.get(url).timeout(const Duration(seconds: 25));
    final vid = v.id.value;

    // Cek ada stream apa saja (coba beberapa klien), untuk menentukan tombol
    // video / suara. Unduhan sebenarnya mencoba ulang sendiri bila ditolak.
    StreamManifest? man;
    Object? last;
    for (final cl in _ytClientSets) {
      try {
        final m = await _ytManifest(yt, vid, cl);
        if (m.audioOnly.isNotEmpty ||
            m.videoOnly.isNotEmpty ||
            m.muxed.isNotEmpty) {
          man = m;
          break;
        }
      } catch (e) {
        last = e;
      }
    }
    if (man == null) {
      throw Exception(
          'YouTube tidak memberi stream untuk video ini (${last ?? 'kosong'}). '
          'Coba lagi nanti, atau video ini dibatasi umur / privat.');
    }
    final hasAudio = man.audioOnly.isNotEmpty || man.muxed.isNotEmpty;
    final hasVideo = man.videoOnly.isNotEmpty || man.muxed.isNotEmpty;

    Fetcher? videoF;
    if (hasVideo) videoF = (name, p) => _ytGetVideo(vid, name, p);
    Fetcher? audioF;
    if (man.audioOnly.isNotEmpty) {
      audioF = (name, p) => _ytGetAudio(vid, name, p);
    } else if (hasAudio) {
      audioF = null; // hanya stream gabungan: suara diambil dari videonya
    }
    if (videoF == null && audioF == null) {
      throw Exception('Tidak ada stream yang bisa diunduh untuk video ini');
    }
    var avatar = '';
    try {
      final ch = await yt.channels
          .get(v.channelId)
          .timeout(const Duration(seconds: 8));
      avatar = ch.logoUrl;
    } catch (_) {}
    return MediaInfo(
      id: vid,
      title: v.title,
      author: v.author,
      cover: v.thumbnails.highResUrl,
      video: videoF,
      audio: audioF,
      audioExt: 'm4a',
      track: v.title,
      artist: v.author,
      avatar: avatar,
    );
  } finally {
    yt.close();
  }
}

// ------------------------------------------------- Instagram & Threads (OG)

Future<Map<String, String>> _ogTags(String url, {Map<String, String>? ua}) async {
  final html = await _getText(url, headers: ua ?? _fbUa);
  final tags = <String, String>{};
  for (final m in RegExp(
          r'<meta[^>]+(?:property|name)="(og:[^"]+)"[^>]+content="([^"]*)"')
      .allMatches(html)) {
    tags[m.group(1)!] = _unesc(m.group(2)!);
  }
  for (final m in RegExp(
          r'<meta[^>]+content="([^"]*)"[^>]+(?:property|name)="(og:[^"]+)"')
      .allMatches(html)) {
    tags.putIfAbsent(m.group(2)!, () => _unesc(m.group(1)!));
  }
  return tags;
}

/// Ambil nilai string JSON `"key":"..."` dari HTML (juga bentuk ter-escape).
String? _jsonStr(String html, String key) {
  for (final re in [
    RegExp('"$key"\\s*:\\s*"([^"]*)"'),
    RegExp('\\\\"$key\\\\"\\s*:\\s*\\\\"(.*?)\\\\"'),
  ]) {
    final m = re.firstMatch(html);
    if (m != null && m.group(1)!.isNotEmpty) return _deepUnesc(m.group(1)!);
  }
  return null;
}

/// Rapikan caption jadi judul singkat.
String _shortTitle(String s, [int max = 80]) {
  final t = s.replaceAll(RegExp(r'\s+'), ' ').trim();
  return t.length > max ? '${t.substring(0, max).trim()}…' : t;
}

MediaInfo _fromUrls({
  required String site,
  required String id,
  required String title,
  required String author,
  String? video,
  String? image,
  String avatar = '',
}) {
  return MediaInfo(
    id: id,
    title: _htmlUnesc(title),
    author: _htmlUnesc(author),
    avatar: avatar,
    track: _htmlUnesc(title),
    cover: image ?? '',
    video: video == null ? null : (n, p) => _httpFetch(video, n, p),
    image: (image != null && video == null)
        ? (n, p) => _httpFetch(image, n, p)
        : null,
  );
}

String _deepUnesc(String s) {
  var t = s;
  for (var i = 0; i < 3; i++) {
    t = t
        .replaceAll(r'\\/', '/')
        .replaceAll(r'\/', '/')
        .replaceAll(r'\\u0026', '&')
        .replaceAll(r'\u0026', '&')
        .replaceAll('&amp;', '&');
  }
  return t;
}

/// Cari link video di halaman embed / HTML Instagram (beberapa bentuk JSON).
String? _igVideoIn(String html) {
  final pats = <RegExp>[
    RegExp(r'"video_url"\s*:\s*"([^"]+)"'),
    RegExp(r'\\"video_url\\"\s*:\s*\\"(.*?)\\"'),
    RegExp(r'"contentUrl"\s*:\s*"([^"]+\.mp4[^"]*)"'),
    RegExp(r'<video[^>]+src="([^"]+)"'),
  ];
  for (final re in pats) {
    final m = re.firstMatch(html);
    if (m != null) {
      final u = _deepUnesc(m.group(1)!);
      if (u.startsWith('http')) return u;
    }
  }
  return null;
}

Future<MediaInfo> _extractInstagram(String url) async {
  final m = RegExp(
          r'instagram\.com/(?:([A-Za-z0-9_.]+)/)?(?:p|reel|reels|tv)/([A-Za-z0-9_-]+)')
      .firstMatch(url);
  if (m == null) {
    throw Exception('Link Instagram tidak dikenali (post atau reel publik).');
  }
  final code = m.group(2)!;
  var urlUser = m.group(1) ?? '';
  if (const {'p', 'reel', 'reels', 'tv'}.contains(urlUser)) urlUser = '';
  String embedHtml = '';
  final isReel = RegExp(r'instagram\.com/(?:[A-Za-z0-9_.]+/)?(?:reel|reels|tv)/')
      .hasMatch(url);
  var tags = <String, String>{};
  try {
    tags = await _ogTags('https://www.instagram.com/p/$code/');
  } catch (_) {}
  var video = tags['og:video:secure_url'] ?? tags['og:video'];
  var image = tags['og:image'];

  // 1) halaman embed: biasanya memuat video_url (og: hanya memberi foto).
  if (video == null) {
    for (final u in [
      'https://www.instagram.com/p/$code/embed/captioned/',
      'https://www.instagram.com/reel/$code/embed/captioned/',
      'https://www.instagram.com/p/$code/embed/',
    ]) {
      try {
        final html = await _getText(u);
        if (embedHtml.isEmpty) embedHtml = html;
        video ??= _igVideoIn(html);
        if (image == null) {
          final im = RegExp(r'class="EmbeddedMediaImage"[^>]*src="([^"]+)"')
              .firstMatch(html);
          if (im != null) image = _deepUnesc(im.group(1)!);
        }
        if (video != null) break;
      } catch (_) {}
    }
  }

  // 2) cadangan terakhir: layanan pihak ketiga yang menyajikan og:video.
  if (video == null) {
    for (final host in ['www.kkinstagram.com', 'www.ddinstagram.com']) {
      try {
        final t = await _ogTags(
            'https://$host/${isReel ? 'reel' : 'p'}/$code/',
            ua: _fbUa);
        final v = t['og:video:secure_url'] ?? t['og:video'];
        if (v != null && v.startsWith('http')) {
          video = v;
          image ??= t['og:image'];
          for (final e in t.entries) {
            tags.putIfAbsent(e.key, () => e.value);
          }
          break;
        }
      } catch (_) {}
    }
  }

  if (video == null && image == null) {
    throw Exception(
        'Media tidak ditemukan. Hanya post/reel publik, dan Instagram sering memblokir permintaan seperti ini.');
  }
  // Reel / tv harus video: jangan diam-diam jatuh ke foto.
  if (video == null && isReel) {
    throw Exception(
        'Video reel tidak bisa diambil (Instagram memblokir). Coba lagi nanti.');
  }
  // Foto profil + nama akun dari halaman embed (bila belum diambil, ambil).
  if (embedHtml.isEmpty) {
    try {
      embedHtml =
          await _getText('https://www.instagram.com/p/$code/embed/captioned/');
    } catch (_) {}
  }
  var avatar = '';
  var user = urlUser;
  if (embedHtml.isNotEmpty) {
    final a = RegExp(r'class="Avatar[^"]*"[^>]*>\s*<img[^>]+src="([^"]+)"')
            .firstMatch(embedHtml)
            ?.group(1) ??
        _jsonStr(embedHtml, 'profile_pic_url');
    if (a != null) avatar = _deepUnesc(a);
    if (user.isEmpty) {
      user = RegExp(r'class="UsernameText"[^>]*>([^<]+)<')
              .firstMatch(embedHtml)
              ?.group(1)
              ?.trim() ??
          _jsonStr(embedHtml, 'username') ??
          '';
    }
  }
  final ogTitle = tags['og:title'] ?? '';
  final who = RegExp(r'^(.*?)\s+(?:on|di)\s+Instagram', caseSensitive: false)
      .firstMatch(ogTitle)
      ?.group(1)
      ?.trim();
  // og:title berbentuk: Nama on Instagram: "caption"
  final cap = RegExp(r'Instagram:\s*[\u201c"](.*)[\u201d"]?\s*$', dotAll: true)
      .firstMatch(ogTitle)
      ?.group(1);
  final title = (cap != null && cap.trim().isNotEmpty)
      ? _shortTitle(cap)
      : (user.isNotEmpty ? 'Instagram @$user' : 'Instagram $code');
  return _fromUrls(
    site: 'instagram',
    id: code,
    title: title,
    author: user.isNotEmpty ? user : (who ?? ''),
    video: video,
    image: image,
    avatar: avatar,
  );
}

Future<MediaInfo> _extractThreads(String url) async {
  final m = RegExp(r'threads\.(?:net|com)/@([A-Za-z0-9_.]+)/post/([A-Za-z0-9_-]+)')
      .firstMatch(url);
  if (m == null) throw Exception('Link Threads tidak dikenali (post publik).');
  final tags = await _ogTags(url);
  var video = tags['og:video:secure_url'] ?? tags['og:video'];
  final image = tags['og:image'];
  var avatar = '';
  String html = '';
  try {
    html = await _getText(url);
    avatar = _jsonStr(html, 'profile_pic_url') ?? '';
  } catch (_) {}
  if (video == null) {
    // og: hanya memberi foto: cari video di data halaman
    try {
      if (html.isEmpty) html = await _getText(url);
      final vm = RegExp(r'"video_versions"\s*:\s*\[\s*\{[^\]]*?"url"\s*:\s*"([^"]+)"')
          .firstMatch(html);
      if (vm != null) {
        final u = _deepUnesc(vm.group(1)!);
        if (u.startsWith('http')) video = u;
      }
      video ??= _igVideoIn(html);
    } catch (_) {}
  }
  if (video == null && image == null) {
    throw Exception(
        'Media tidak ditemukan. Hanya post publik yang berisi video atau foto.');
  }
  final desc = tags['og:description'] ?? '';
  return _fromUrls(
    site: 'threads',
    id: m.group(2)!,
    title: desc.trim().isNotEmpty
        ? _shortTitle(desc)
        : 'Threads @${m.group(1)}',
    author: m.group(1)!,
    video: video,
    image: image,
    avatar: avatar,
  );
}

// ---------------------------------------------------------------- Telegram

Future<MediaInfo> _extractTelegram(String url) async {
  final m = RegExp(r't\.me/(?:s/)?([A-Za-z0-9_]+)/(\d+)').firstMatch(url);
  if (m == null) {
    throw Exception('Link Telegram tidak dikenali (contoh: t.me/channel/123).');
  }
  final ch = m.group(1)!;
  final no = m.group(2)!;
  final html = await _getText('https://t.me/$ch/$no?embed=1&mode=tme');
  String? first(RegExp re) {
    final g = re.firstMatch(html)?.group(1);
    return g == null ? null : _unesc(g);
  }

  final video = first(RegExp(r'<video[^>]*\ssrc="([^"]+)"'));
  final audio = first(RegExp(r'<audio[^>]*\ssrc="([^"]+)"'));
  final photo = first(RegExp(
      r"tgme_widget_message_photo_wrap[^>]*background-image:url\('([^']+)'\)"));
  final thumb = first(RegExp(
      r"tgme_widget_message_video_thumb[^>]*background-image:url\('([^']+)'\)"));
  final text = first(RegExp(
      r'<div class="tgme_widget_message_text[^>]*>(.*?)</div>',
      dotAll: true));
  if (video == null && audio == null && photo == null) {
    throw Exception(
        'Media tidak ditemukan. Hanya channel publik dengan video, audio, atau foto yang didukung.');
  }
  final title = (text ?? '$ch/$no')
      .replaceAll(RegExp(r'<[^>]+>'), ' ')
      .replaceAll(RegExp(r'\s+'), ' ')
      .trim();
  return MediaInfo(
    id: '${ch}_$no',
    title: title.isEmpty ? '$ch/$no' : title,
    author: ch,
    cover: thumb ?? photo ?? '',
    video: video == null ? null : (n, p) => _httpFetch(video, n, p),
    audio: audio == null
        ? null
        : (n, p) async {
            // audio Telegram umumnya ogg: ubah ke m4a supaya tag + cover bisa
            // ditanam dan bisa diputar di mana saja
            final src = await _httpFetch(audio, '$n.src', (x) => p(x * .8));
            final out = File('${src.path}.m4a');
            await _ffmpegRun([
              '-y',
              '-i',
              src.path,
              '-vn',
              '-c:a',
              'aac',
              '-b:a',
              '192k',
              out.path,
            ]);
            p(1);
            return out;
          },
    audioExt: 'm4a',
    image: (photo != null && video == null)
        ? (n, p) => _httpFetch(photo, n, p)
        : null,
  );
}

// ===========================================================================
// Kartu (cover + musik): digambar sekali, lalu FFmpeg menganimasikan berdasarkan
// WAKTU VIDEO. Tidak merekam layar, jadi tidak bisa glitch saat layar bergeser.
// ===========================================================================

String _mmss(int s) => '${s ~/ 60}:${(s % 60).toString().padLeft(2, '0')}';

Future<double> _mediaDuration(File f) async {
  final c = VideoPlayerController.file(f);
  try {
    await c.initialize();
    return c.value.duration.inMilliseconds / 1000.0;
  } finally {
    await c.dispose();
  }
}

// ===========================================================================
// Kartu musik ala iPhone (menu tahan-item > Buat kartu, khusus audio).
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
Future<ui.Image> _renderBaseImage(ui.Image cover, String artist, String wm) {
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

class _TitleImgs {
  _TitleImgs(this.title, this.period);
  final Uint8List title;
  final int period; // 0 = judul muat, tidak bergerak
}

Future<_TitleImgs> _renderTitle(String raw) async {
  final text = raw.length > 90 ? '${raw.substring(0, 90)}\u2026' : raw;
  final tp = TextPainter(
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
  final y = (_titleH - tp.height) / 2;
  if (tp.width <= _titleW) {
    final png = await _pngOf(_titleW.toInt(), _titleH.toInt(),
        (c) => tp.paint(c, Offset(0, y)));
    return _TitleImgs(png, 0);
  }
  // Teks dimulai setelah zona pudar kiri (lead). Dua salinan berurutan supaya
  // gerakannya berulang mulus. Lebar dibulatkan ke kelipatan 64.
  const lead = 26.0;
  final period = (tp.width + 90).ceil();
  final w = (((lead + period * 2).ceil() + 63) ~/ 64) * 64;
  final png = await _pngOf(w, _titleH.toInt(), (c) {
    tp.paint(c, Offset(lead, y));
    tp.paint(c, Offset(lead + period.toDouble(), y));
  });
  return _TitleImgs(png, period);
}

/// Tepi pudar judul: gradasi dari warna kartu (diambil dari gambar dasar) ke
/// transparan, ditempel di ujung kiri dan kanan jendela judul.
Future<Uint8List> _edgePng(Color tint, bool rightSide) {
  return _pngOf(24, _titleH.toInt(), (c) {
    c.drawRect(
      Rect.fromLTWH(0, 0, 24, _titleH),
      Paint()
        ..shader = ui.Gradient.linear(
          Offset(rightSide ? 24 : 0, 0),
          Offset(rightSide ? 0 : 24, 0),
          [tint, tint.withAlpha(0)],
        ),
    );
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


bool _cardOpen = false;

/// Formulir kartu di dalam popup kaca ringan.
class _CardForm extends StatelessWidget {
  const _CardForm({
    required this.ctl,
    required this.onRun,
    required this.onCancel,
  });
  final _CardCtl ctl;
  final VoidCallback onRun;
  final VoidCallback onCancel;

  Widget _pill(String label, IconData? icon, VoidCallback onTap,
      {bool primary = false}) {
    return TpPressable(
      scale: .96,
      onTap: onTap,
      child: Container(
        height: 46,
        alignment: Alignment.center,
        decoration: BoxDecoration(
          color: primary ? _w(.92) : _w(.10),
          borderRadius: BorderRadius.circular(23),
          border: Border.all(color: primary ? _w(.92) : _w(.16)),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (icon != null) ...[
              Icon(icon, size: 18,
                  color: primary ? const Color(0xFF101114) : Colors.white),
              const SizedBox(width: 8),
            ],
            Text(
              label,
              style: TextStyle(
                fontWeight: FontWeight.w700,
                color: primary ? const Color(0xFF101114) : Colors.white,
              ),
            ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    // Saat membuat video: layar proses (tidak bisa ditutup).
    return ValueListenableBuilder<bool>(
      valueListenable: ctl.busyN,
      builder: (context, busy, _) => busy ? _CardProgress(ctl: ctl) : _form(),
    );
  }

  Widget _form() {
    final s = ctl.viewS;
    return AnimatedBuilder(
      animation: ctl,
      builder: (context, _) => Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Center(
            child: ctl.image == null
                ? Container(
                    width: s,
                    height: s,
                    decoration: BoxDecoration(
                      color: _w(.07),
                      borderRadius: BorderRadius.circular(22),
                      border: Border.all(color: _w(.10)),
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
          _pill(ctl.image == null ? 'Pilih gambar' : 'Ganti gambar',
              Icons.photo_library_rounded, ctl.pick),
          const SizedBox(height: 12),
          TextField(controller: ctl.title, decoration: _fieldDeco('Nama musik')),
          const SizedBox(height: 10),
          TextField(
              controller: ctl.artist, decoration: _fieldDeco('Nama penulis')),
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
              CupertinoSwitch(value: ctl.shake, onChanged: ctl.setShake),
            ],
          ),
          ValueListenableBuilder<String>(
            valueListenable: ctl.status,
            builder: (context, v, _) => v.isEmpty
                ? const SizedBox(height: 4)
                : Padding(
                    padding: const EdgeInsets.only(top: 8, left: 2),
                    child: Text(v,
                        style: const TextStyle(color: _muted, fontSize: 13)),
                  ),
          ),
          const SizedBox(height: 12),
          Row(
            children: [
              Expanded(child: _pill('Batal', null, onCancel)),
              const SizedBox(width: 10),
              Expanded(child: _pill('Buat', null, onRun, primary: true)),
            ],
          ),
        ],
      ),
    );
  }
}

/// Buat video kartu dari item audio di Pustaka (menu tahan-item > Buat kartu).
Future<void> openCardMaker(
  BuildContext host,
  LibItem item, {
  required void Function(LibItem item) onSaved,
}) {
  if (_cardOpen) return Future.value();
  _cardOpen = true;
  final viewS = math.min(260.0, MediaQuery.of(host).size.width - 150);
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
      final baseImg = await _renderBaseImage(
          cover, ctl.artist.text.trim(), _cardWmMemo);
      final basePng = await baseImg.toByteData(format: ui.ImageByteFormat.png);
      final baseRaw =
          await baseImg.toByteData(format: ui.ImageByteFormat.rawRgba);
      baseImg.dispose();
      await File('${dir.path}/base.png')
          .writeAsBytes(basePng!.buffer.asUint8List());
      Color px(int x, int y) {
        final raw = baseRaw!;
        final o = (y * _baseW + x) * 4;
        return Color.fromARGB(
            255, raw.getUint8(o), raw.getUint8(o + 1), raw.getUint8(o + 2));
      }

      final ti = await _renderTitle(title);
      await File('${dir.path}/title.png').writeAsBytes(ti.title);
      final marquee = ti.period > 0;
      if (marquee) {
        final yy = (_titleCy + _ov).round();
        await File('${dir.path}/edgeL.png').writeAsBytes(
            await _edgePng(px((_titleX + _ov + 2).round(), yy), false));
        await File('${dir.path}/edgeR.png').writeAsBytes(await _edgePng(
            px((_titleX + _titleW + _ov - 3).round(), yy), true));
      }

      prog(.10, 'Membaca audio...');
      final src = await _resolveItemFile(item);
      final pcmPath = '${dir.path}/audio.pcm';
      await _ffmpegRun([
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

      // Progress (kapsul abu, kedua ujung bulat) + label waktu digambar dalam
      // satu gambar per 0,25 detik -> tidak perlu filter mask/geser yang rumit.
      prog(.40, 'Membuat progress dan label waktu...');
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
          prog(.40 + .06 * (i / nStrip), 'Membuat progress dan label waktu...');
        }
      }

      // ---- susun video: semua ditempel langsung di atas video yuv420p
      final d = dur.toStringAsFixed(3);
      final sx = (_progX + _ov).round(), sy = (_progY + _ov).round();
      final tx = (_titleX + _ov).round(), ty = (_titleY + _ov).round();
      final ex = (_eqX + _ov).round(), ey = (_eqY + _ov).round();
      final tw = _titleW.toInt(), th = _titleH.toInt();
      String graph(bool shake) => <String>[
            '[0:v]format=yuv420p[b0]',
            if (marquee)
              "[4:v]format=rgba,crop=w=$tw:h=$th:x='mod(max(t-$_marqueeHold,0)*$_marqueeSpeed,${ti.period})':y=0[tf]"
            else
              '[4:v]format=rgba[tf]',
            '[b0][3:v]overlay=$sx:$sy:format=auto[v1]',
            '[v1][tf]overlay=$tx:$ty:format=auto[v2]',
            if (marquee) ...[
              '[v2][5:v]overlay=$tx:$ty:format=auto[v3a]',
              '[v3a][6:v]overlay=${tx + tw - 24}:$ty:format=auto[v3]',
            ] else
              '[v2]copy[v3]',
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
            '-loop', '1', '-framerate', '$_cFps', '-i', '${dir.path}/title.png',
            if (marquee) ...[
              '-loop', '1', '-framerate', '$_cFps', '-i', '${dir.path}/edgeL.png',
              '-loop', '1', '-framerate', '$_cFps', '-i', '${dir.path}/edgeR.png',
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
        await _ffmpegRun(ffArgs(ctl.shake));
      } catch (e) {
        if (!ctl.shake) rethrow;
        // goyang gagal di perangkat ini -> ulangi tanpa goyang
        prog(.47, 'Goyang gagal, mengulang tanpa goyang...');
        await _ffmpegRun(ffArgs(false));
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
      onSaved(LibItem(
        name: r?['name'] ?? name,
        path: r?['path'] ?? '',
        uri: r?['uri'] ?? '',
        kind: 'video',
        folder: sub,
      ));
      if (host.mounted) Navigator.of(host, rootNavigator: true).pop();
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

  return showTpSheet(
    host,
    title: 'Buat kartu',
    subtitle: item.name,
    locked: ctl.busyN,
    child: _CardForm(
      ctl: ctl,
      onRun: run,
      onCancel: () {
        if (!ctl.busy) Navigator.of(host, rootNavigator: true).pop();
      },
    ),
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
// Kartu downloader generik (satu kartu per situs) + menu edit
// ===========================================================================

/// Label kecil di atas pilihan (tanpa tombol; menu edit sekarang ada di menu
/// tahan-item pada Pustaka).
class _OptionLabel extends StatelessWidget {
  const _OptionLabel(this.text);
  final String text;

  @override
  Widget build(BuildContext context) {
    return Padding(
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
}

class MediaCard extends StatefulWidget {
  const MediaCard({super.key, required this.site, required this.onSaved});
  final SiteDef site;
  final void Function(LibItem item) onSaved;

  @override
  State<MediaCard> createState() => _MediaCardState();
}

class _MediaCardState extends State<MediaCard> {
  final _url = TextEditingController();
  final _wmText = TextEditingController();
  final Map<String, File> _cache = {};

  bool _open = false;
  bool _checking = false;
  bool _downloading = false;
  double? _progress;
  String _status = '';
  String _warn = '';
  MediaInfo? _info;
  List<Kind> _kinds = const [];
  int _kindIdx = -1;
  int _wmIdx = -1;

  // Custom + Musik: video / gambar pilihan pengguna
  File? _custom;
  bool _customVideo = false;
  double _customDur = 0;
  String _customName = '';
  double? _audioDur;

  SiteDef get _site => widget.site;
  bool get _busy => _checking || _downloading;

  Kind? get _kind =>
      (_kindIdx >= 0 && _kindIdx < _kinds.length) ? _kinds[_kindIdx] : null;

  List<String> get _wmLabels => _site.tiktok
      ? const ['Tanpa', 'TikTok', 'Custom']
      : const ['Tanpa', 'Custom'];

  /// 0 = tanpa, 1 = watermark situs (TikTok), 2 = teks custom, -1 = belum dipilih.
  int get _wmKind =>
      _wmIdx < 0 ? -1 : (_site.tiktok ? _wmIdx : (_wmIdx == 1 ? 2 : 0));

  bool get _canDownload {
    final k = _kind;
    if (_info == null || k == null) return false;
    if (k == Kind.customAudio) return _custom != null;
    if (k != Kind.video) return true;
    final w = _wmKind;
    if (w == 0 || w == 1) return true;
    return w == 2 && _wmText.text.trim().isNotEmpty;
  }

  void expand() {
    if (!_open) setState(() => _open = true);
  }

  void collapse() {
    if (_open) setState(() => _open = false);
  }

  @override
  void dispose() {
    _url.dispose();
    _wmText.dispose();
    super.dispose();
  }

  String _id() => _safe(_info?.id ?? 'x');

  String _folder(Kind k) {
    switch (k) {
      case Kind.video:
        return 'Toolpack/${_site.name}/Video';
      case Kind.audio:
        return 'Toolpack/${_site.name}/${_site.audioLabel}';
      case Kind.customAudio:
        return 'Toolpack/${_site.name}/Custom-Musik';
      case Kind.photo:
        return 'Toolpack/${_site.name}/Foto';
    }
  }

  // ------------------------------------------------------------------ cek

  Future<void> _check() async {
    final u = _url.text.trim();
    if (u.isEmpty) {
      setState(() => _status = 'Masukkan link dulu.');
      return;
    }
    _cache.clear();
    setState(() {
      _checking = true;
      _progress = null;
      _status = 'Mengambil data...';
      _warn = '';
      _info = null;
      _kinds = const [];
      _kindIdx = -1;
      _wmIdx = -1;
      _custom = null;
      _customDur = 0;
      _customName = '';
      _audioDur = null;
    });
    try {
      final info = await _site.extract(u).timeout(const Duration(seconds: 45));
      final kinds = _site.kinds(info);
      if (kinds.isEmpty) throw Exception('Tidak ada media yang bisa diunduh');
      if (!mounted) return;
      setState(() {
        _info = info;
        _kinds = kinds;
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

  // ------------------------------------------------------------ sumber file

  Future<File> _srcFile(String key, Fetcher f, String name) async {
    final k = '${_id()}-$key';
    final hit = _cache[k];
    if (hit != null && await hit.exists()) return hit;
    final file = await f(name, (p) {
      if (mounted && _downloading && (p - (_progress ?? 0)).abs() >= .01) {
        setState(() => _progress = p);
      }
    });
    _cache[k] = file;
    return file;
  }

  // ------------------------------------------------------- custom + musik

  String _durWarn() {
    final a = _audioDur;
    if (a == null || !_customVideo) return '';
    if (_customDur > a + .05) {
      return 'Durasi video (${_mmss(_customDur.round())}) lebih panjang dari '
          'suaranya (${_mmss(a.round())}). Video tidak dibuat. Pilih video '
          'yang durasinya sama atau lebih pendek dari suara.';
    }
    return '';
  }

  Future<void> _pickCustom() async {
    if (_busy) return;
    try {
      final x = await ImagePicker().pickMedia();
      if (x == null) return;
      final p = x.path;
      final ext = p.toLowerCase().split('.').last;
      const vids = {'mp4', 'mov', 'mkv', 'webm', '3gp', 'avi', 'm4v'};
      final mt = x.mimeType ?? '';
      final isVideo = mt.startsWith('video') || vids.contains(ext);
      var dur = 0.0;
      if (isVideo) dur = await _mediaDuration(File(p));
      if (!mounted) return;
      setState(() {
        _custom = File(p);
        _customVideo = isVideo;
        _customDur = dur;
        _customName = x.name;
        _status = '';
        _warn = _durWarn();
      });
    } catch (e) {
      if (mounted) setState(() => _status = 'Gagal memilih file: $e');
    }
  }

  /// Video / gambar pilihan + suara. Video selesai -> suara ikut berhenti tepat
  /// di situ. Video lebih panjang dari suara -> tidak dibuat (ada peringatan).
  /// Gambar: durasi mengikuti suara.
  Future<void> _makeCustom(String out, File audio, double adur) async {
    final c = _custom!;
    if (_customVideo) {
      final dur = _customDur;
      await _ffmpegRun([
        '-y',
        '-i',
        c.path,
        '-i',
        audio.path,
        '-map',
        '0:v:0',
        '-map',
        '1:a:0',
        '-vf',
        'scale=trunc(iw/2)*2:trunc(ih/2)*2',
        '-c:v',
        'libx264',
        '-preset',
        'ultrafast',
        '-crf',
        '24',
        '-pix_fmt',
        'yuv420p',
        '-c:a',
        'aac',
        '-b:a',
        '192k',
        '-shortest',
        '-t',
        dur.toStringAsFixed(3),
        '-movflags',
        '+faststart',
        out,
      ]);
    } else {
      await _ffmpegRun([
        '-y',
        '-loop',
        '1',
        '-framerate',
        '30',
        '-i',
        c.path,
        '-i',
        audio.path,
        '-map',
        '0:v:0',
        '-map',
        '1:a:0',
        '-vf',
        'scale=w=1080:h=1920:force_original_aspect_ratio=decrease:'
            'force_divisible_by=2,format=yuv420p',
        '-c:v',
        'libx264',
        '-preset',
        'ultrafast',
        '-tune',
        'stillimage',
        '-crf',
        '26',
        '-c:a',
        'aac',
        '-b:a',
        '192k',
        '-shortest',
        '-t',
        adur.toStringAsFixed(3),
        '-movflags',
        '+faststart',
        out,
      ]);
    }
  }

  // --------------------------------------------------------------- simpan

  String _tagTitle = '';
  String _tagArtist = '';
  File? _tagCover;

  Future<LibItem> _save(
    File f,
    String sub,
    String name,
    String mime,
    String kind,
  ) async {
    if (kind != 'image') {
      f = await _embedTags(
        f,
        title: _tagTitle,
        artist: _tagArtist,
        coverPath: _tagCover?.path ?? '',
      );
    }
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
    final info = _info;
    final kind = _kind;
    if (info == null || kind == null || !_canDownload) return;
    final id = _id();
    final sid = _site.id;
    setState(() {
      _downloading = true;
      _progress = 0;
      _status = 'Mengunduh...';
      _warn = '';
    });
    try {
      final tmp = await getTemporaryDirectory();
      final customWm = kind == Kind.video && _wmKind == 2;
      final LibItem item;
      // cover + judul + artis ikut ditanam ke dalam file saat disimpan
      _tagTitle = info.track.isNotEmpty ? info.track : info.title;
      _tagArtist = info.author;
      _tagCover = kind == Kind.photo ? null : await _fetchCover(info);

      void onStatus(String m) {
        if (mounted) {
          setState(() {
            _progress = null;
            _status = m;
          });
        }
      }

      if (kind == Kind.photo) {
        final name = '$sid-$id.jpg';
        final f = await _srcFile('i', info.image!, name);
        item = await _save(f, _folder(kind), name, 'image/jpeg', 'image');
      } else if (kind == Kind.video && !customWm) {
        final siteWm = _wmKind == 1 && info.videoWm != null;
        final name = siteWm ? '$sid-wm-$id.mp4' : '$sid-$id.mp4';
        final f = await _srcFile(
            siteWm ? 'wv' : 'v', siteWm ? info.videoWm! : info.video!, name);
        item = await _save(f, _folder(kind), name, 'video/mp4', 'video');
      } else if (kind == Kind.video) {
        // Watermark teks custom
        final video = await _srcFile('v', info.video!, '$sid-$id-v.mp4');
        onStatus('Membuat watermark...');
        final size = await _videoSize(video);
        final png = await _wmPng(_wmText.text.trim(), size);
        final name = '$sid-$id-teks.mp4';
        final out = '${tmp.path}/$name';
        onStatus('Memproses (FFmpeg)...');
        await _ffmpegRun([
          '-y',
          '-i',
          video.path,
          '-i',
          png.path,
          '-filter_complex',
          '[0:v][1:v]overlay=W-w-28:H-h-40[v]',
          '-map',
          '[v]',
          '-map',
          '0:a?',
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
        item = await _save(File(out), _folder(kind), name, 'video/mp4', 'video');
      } else if (kind == Kind.audio && info.audio != null) {
        final ext = info.audioExt;
        final name = '$sid-$id.$ext';
        final f = await _srcFile('a', info.audio!, name);
        item = await _save(f, _folder(kind), name,
            ext == 'mp3' ? 'audio/mpeg' : 'audio/mp4', 'audio');
      } else if (kind == Kind.audio) {
        // Tidak ada sumber audio terpisah: ambil suaranya dari video.
        final src = await _srcFile('v', info.video!, '$sid-$id-v.mp4');
        onStatus('Mengambil suara (FFmpeg)...');
        final name = '$sid-$id.m4a';
        final out = '${tmp.path}/$name';
        await _ffmpegRun(
            ['-y', '-i', src.path, '-vn', '-c:a', 'aac', '-b:a', '192k', out]);
        item = await _save(File(out), _folder(kind), name, 'audio/mp4', 'audio');
      } else {
        // Custom + Musik
        final audio = info.audio != null
            ? await _srcFile(
                'a', info.audio!, '$sid-$id-a.${info.audioExt}')
            : await _srcFile('v', info.video!, '$sid-$id-v.mp4');
        onStatus('Memeriksa durasi...');
        final adur = await _mediaDuration(audio);
        _audioDur = adur;
        if (_customVideo && _customDur <= 0) {
          throw Exception('Durasi video tidak bisa dibaca');
        }
        if (_customVideo && _customDur > adur + .05) {
          if (mounted) {
            setState(() {
              _warn = _durWarn();
              _status = '';
            });
          }
          return; // video lebih panjang dari suara: tidak dibuat
        }
        onStatus('Menggabungkan video dan suara (FFmpeg)...');
        final name = '$sid-$id-custom.mp4';
        final out = '${tmp.path}/$name';
        await _makeCustom(out, audio, adur);
        item = await _save(File(out), _folder(kind), name, 'video/mp4', 'video');
      }
      if (kind != Kind.photo) await _saveMeta(item, info, cover: _tagCover);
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
            child: Icon(_site.icon, size: 28),
          ),
          const SizedBox(width: 16),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  '${_site.name} Downloader',
                  style: const TextStyle(
                      fontSize: 18, fontWeight: FontWeight.w700),
                ),
                Text(
                  _site.desc,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(color: _muted),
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

  Widget _customPicker() {
    final c = _custom;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const _OptionLabel('Custom + musik'),
        const Padding(
          padding: EdgeInsets.only(left: 6, bottom: 12),
          child: Text(
            'Pilih video atau gambar dari galeri, lalu digabung dengan suara '
            'dari link ini. Video selesai = suara ikut berhenti. Video tidak '
            'boleh lebih panjang dari suaranya.',
            style: TextStyle(color: _muted, fontSize: 13, height: 1.35),
          ),
        ),
        Row(
          children: [
            if (c != null)
              Padding(
                padding: const EdgeInsets.only(right: 12),
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(14),
                  child: SizedBox(
                    width: 64,
                    height: 64,
                    child: _customVideo
                        ? Container(
                            color: _w(.08),
                            child: const Icon(Icons.movie_rounded, size: 26),
                          )
                        : Image.file(c,
                            fit: BoxFit.cover,
                            cacheWidth: 200,
                            errorBuilder: (_, __, ___) =>
                                Container(color: _w(.08))),
                  ),
                ),
              ),
            Expanded(
              child: c == null
                  ? const Text('Belum ada yang dipilih',
                      style: TextStyle(color: _muted))
                  : Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(_customName,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style:
                                const TextStyle(fontWeight: FontWeight.w600)),
                        Text(
                          _customVideo
                              ? 'Video · ${_mmss(_customDur.round())}'
                              : 'Gambar · durasi mengikuti suara',
                          style: const TextStyle(color: _muted, fontSize: 13),
                        ),
                      ],
                    ),
            ),
          ],
        ),
        const SizedBox(height: 12),
        TpButton(
          label: c == null ? 'Pilih video / gambar' : 'Ganti pilihan',
          icon: Icons.perm_media_rounded,
          onTap: _busy ? null : _pickCustom,
        ),
        TpReveal(
          show: _warn.isNotEmpty,
          child: Padding(
            padding: const EdgeInsets.only(top: 12, left: 4),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Icon(Icons.warning_amber_rounded,
                    size: 20, color: Color(0xFFFFB454)),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    _warn,
                    style: const TextStyle(
                        color: Color(0xFFFFB454), fontSize: 13.5, height: 1.35),
                  ),
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }

  Widget _body() {
    final info = _info;
    final kind = _kind;
    final title = (info?.title ?? '').isEmpty ? '(tanpa judul)' : info!.title;
    final by = (info?.author ?? '').isEmpty ? '' : ' — @${info!.author}';

    return Padding(
      padding: const EdgeInsets.only(top: 18),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          TextField(
            controller: _url,
            readOnly: _busy,
            keyboardType: TextInputType.url,
            decoration: _fieldDeco(_site.hint),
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
            show: info != null,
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
                        child: (info == null || info.cover.isEmpty)
                            ? Container(
                                color: _w(.08),
                                child: Icon(_site.icon, size: 28),
                              )
                            : Image.network(
                                info.cover,
                                fit: BoxFit.cover,
                                errorBuilder: (_, __, ___) =>
                                    Container(color: _w(.08)),
                              ),
                      ),
                    ),
                    const SizedBox(width: 14),
                    Expanded(
                      child: Text(
                        '$title$by',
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
                  labels: [for (final k in _kinds) _site.label(k)],
                  index: _kindIdx,
                  onChanged: (i) => setState(() {
                    _kindIdx = i;
                    _warn = '';
                    if (_kinds[i] != Kind.video) _wmIdx = -1;
                  }),
                ),
                // Video: opsi watermark
                TpReveal(
                  show: kind == Kind.video,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      const _OptionLabel('Opsi video · watermark'),
                      TpChoice(
                        labels: _wmLabels,
                        index: _wmIdx,
                        onChanged: (i) => setState(() => _wmIdx = i),
                      ),
                      TpReveal(
                        show: _wmKind == 2,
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
                // Custom + Musik
                TpReveal(
                  show: kind == Kind.customAudio,
                  child: _customPicker(),
                ),
                if (kind == Kind.video || kind == Kind.audio)
                  const Padding(
                    padding: EdgeInsets.only(top: 12, left: 6),
                    child: Text(
                      'Mau diedit (suara, warna, kartu)? Unduh dulu, lalu tahan '
                      'item di Pustaka.',
                      style: TextStyle(color: _muted, fontSize: 13),
                    ),
                  ),
                TpReveal(
                  show: _canDownload,
                  child: Padding(
                    padding: const EdgeInsets.only(top: 18),
                    child: TpButton(
                      label: kind == Kind.customAudio ? 'Buat video' : 'Download',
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
