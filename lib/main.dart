import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:gal/gal.dart';
import 'package:http/http.dart' as http;
import 'package:liquid_glass_widgets/liquid_glass_widgets.dart';
import 'package:path_provider/path_provider.dart';
import 'package:url_launcher/url_launcher.dart';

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
        colorSchemeSeed: const Color(0xFF7A5CFF),
      ),
      // Paket glass tidak menyediakan Material ancestor; tanpa ini teks bergaris kuning.
      builder: (context, child) =>
          Material(type: MaterialType.transparency, child: child!),
      home: const Shell(),
    );
  }
}

// ---------------------------------------------------------------------------
// Shell: GlassScaffold + GlassTabBar.minimizable
// ---------------------------------------------------------------------------

class Shell extends StatefulWidget {
  const Shell({super.key});

  @override
  State<Shell> createState() => _ShellState();
}

class _ShellState extends State<Shell> {
  int _tab = 0;
  final List<String> _history = [];

  // Bar mengecil jadi lingkaran saat scroll turun, membesar lagi saat scroll naik / tap.
  final _minimize = GlassTabBarMinimizeController(
    behavior: GlassBarMinimizeBehavior.onScrollDown,
  );

  @override
  void dispose() {
    _minimize.dispose();
    super.dispose();
  }

  void _saved(String name) => setState(() => _history.insert(0, name));

  void _goHome() => setState(() => _tab = 0);

  @override
  Widget build(BuildContext context) {
    final pages = <Widget>[
      HomePage(history: _history, onSaved: _saved),
      SearchPage(onOpenTikTok: _goHome),
      LibraryPage(history: _history),
      const MePage(),
    ];

    return GlassScaffold(
      background: Image.asset('assets/wallpaper.jpg', fit: BoxFit.cover),
      statusBarStyle: GlassStatusBarStyle.light,
      body: Stack(
        children: [
          NotificationListener<ScrollNotification>(
            onNotification: (n) {
              _minimize.handleNotification(n);
              return false;
            },
            child: pages[_tab],
          ),
          if (_history.isNotEmpty)
            Positioned(
              left: 16,
              right: 16,
              bottom: MediaQuery.of(context).padding.bottom + 96,
              child: _MiniPill(name: _history.first),
            ),
        ],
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

// ---------------------------------------------------------------------------
// Helper tampilan
// ---------------------------------------------------------------------------

EdgeInsets _pagePadding(BuildContext context) => EdgeInsets.fromLTRB(
      18,
      MediaQuery.of(context).padding.top + 28,
      18,
      160, // ruang untuk navbar kaca di bawah
    );

const _cardColor = Color(0xE614161C);
const _muted = Color(0xFF9A9CA5);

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

String _greeting() {
  final h = DateTime.now().hour;
  if (h < 11) return 'Selamat pagi';
  if (h < 15) return 'Selamat siang';
  if (h < 18) return 'Selamat sore';
  return 'Selamat malam';
}

// ---------------------------------------------------------------------------
// Halaman
// ---------------------------------------------------------------------------

class HomePage extends StatefulWidget {
  const HomePage({super.key, required this.history, required this.onSaved});
  final List<String> history;
  final void Function(String name) onSaved;

  @override
  State<HomePage> createState() => _HomePageState();
}

class _HomePageState extends State<HomePage> {
  final _ttKey = GlobalKey();

  void _openTikTok() {
    final c = _ttKey.currentContext;
    if (c != null) {
      Scrollable.ensureVisible(c,
          alignment: .15, duration: const Duration(milliseconds: 450));
    }
  }

  @override
  Widget build(BuildContext context) {
    final count = widget.history.length;
    return ListView(
      padding: _pagePadding(context),
      children: [
        _Title(_greeting()),
        // Grid 2 kolom ala beranda musik
        GridView.count(
          shrinkWrap: true,
          physics: const NeverScrollableScrollPhysics(),
          crossAxisCount: 2,
          mainAxisSpacing: 10,
          crossAxisSpacing: 10,
          childAspectRatio: 2.9,
          children: [
            _ToolTile(
                icon: Icons.music_note_rounded,
                color: const Color(0xFFFF4D6D),
                label: 'TikTok',
                onTap: _openTikTok),
            const _ToolTile(
                icon: Icons.camera_alt_rounded,
                color: Color(0xFFB45CFF),
                label: 'Instagram',
                soon: true),
            const _ToolTile(
                icon: Icons.play_arrow_rounded,
                color: Color(0xFFFF3B30),
                label: 'YouTube',
                soon: true),
            const _ToolTile(
                icon: Icons.image_rounded,
                color: Color(0xFF30C0C8),
                label: 'Edit Gambar',
                soon: true),
          ],
        ),
        const SizedBox(height: 14),
        _Card(
          child: Row(
            children: [
              const Text('🔥', style: TextStyle(fontSize: 44)),
              const SizedBox(width: 14),
              Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    '$count unduhan hari ini',
                    style: const TextStyle(
                        fontSize: 18, fontWeight: FontWeight.w700),
                  ),
                  const Text('Percikan', style: TextStyle(color: _muted)),
                ],
              ),
            ],
          ),
        ),
        const Padding(
          padding: EdgeInsets.fromLTRB(4, 14, 0, 12),
          child: Text('Downloader',
              style: TextStyle(fontSize: 24, fontWeight: FontWeight.w800)),
        ),
        TikTokCard(key: _ttKey, onSaved: widget.onSaved),
        if (widget.history.isNotEmpty) ...[
          const Padding(
            padding: EdgeInsets.fromLTRB(4, 14, 0, 12),
            child: Text('Lanjutkan',
                style: TextStyle(fontSize: 24, fontWeight: FontWeight.w800)),
          ),
          SizedBox(
            height: 150,
            child: ListView.separated(
              scrollDirection: Axis.horizontal,
              itemCount: widget.history.length,
              separatorBuilder: (_, __) => const SizedBox(width: 12),
              itemBuilder: (_, i) => Container(
                width: 130,
                padding: const EdgeInsets.all(14),
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(26),
                  gradient: LinearGradient(
                    begin: Alignment.topLeft,
                    end: Alignment.bottomRight,
                    colors: [
                      HSLColor.fromAHSL(1, (i * 57.0 + 260) % 360, .6, .38)
                          .toColor(),
                      const Color(0xFF14161C),
                    ],
                  ),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    const Icon(Icons.check_circle_rounded, size: 28),
                    Text(widget.history[i],
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(fontWeight: FontWeight.w700)),
                  ],
                ),
              ),
            ),
          ),
        ],
      ],
    );
  }
}

class _ToolTile extends StatelessWidget {
  const _ToolTile({
    required this.icon,
    required this.color,
    required this.label,
    this.onTap,
    this.soon = false,
  });
  final IconData icon;
  final Color color;
  final String label;
  final VoidCallback? onTap;
  final bool soon;

  @override
  Widget build(BuildContext context) {
    return Opacity(
      opacity: soon ? .55 : 1,
      child: Material(
        color: _cardColor,
        borderRadius: BorderRadius.circular(22),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: soon ? null : onTap,
          child: Row(
            children: [
              Container(
                width: 56,
                color: color.withAlpha(60),
                alignment: Alignment.center,
                child: Icon(icon, color: color, size: 28),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Text(label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                        fontSize: 16, fontWeight: FontWeight.w700)),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Pil kecil di atas navbar, mirip mini-player: menampilkan unduhan terakhir.
class _MiniPill extends StatelessWidget {
  const _MiniPill({required this.name});
  final String name;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
      decoration: BoxDecoration(
        color: const Color(0xCC1E2026),
        borderRadius: BorderRadius.circular(999),
        border: Border.all(color: Colors.white24),
      ),
      child: Row(
        children: [
          const Icon(Icons.download_done_rounded),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(fontWeight: FontWeight.w700)),
                const Text('Selesai diunduh',
                    style: TextStyle(color: _muted, fontSize: 12)),
              ],
            ),
          ),
        ],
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
      padding: _pagePadding(context),
      children: [
        const _Title('Cari'),
        TextField(
          onChanged: (v) => setState(() => _q = v),
          decoration: InputDecoration(
            hintText: 'Cari tools...',
            prefixIcon: const Icon(Icons.search_rounded),
            filled: true,
            fillColor: _cardColor,
            border: OutlineInputBorder(
              borderRadius: BorderRadius.circular(24),
              borderSide: BorderSide.none,
            ),
          ),
        ),
        const SizedBox(height: 14),
        if (hit)
          _Card(
            padding: EdgeInsets.zero,
            child: ListTile(
              leading: const Icon(Icons.music_note_rounded),
              title: const Text('TikTok Downloader'),
              onTap: widget.onOpenTikTok,
            ),
          )
        else if (q.isNotEmpty)
          const Text('Tidak ditemukan.', style: TextStyle(color: _muted)),
      ],
    );
  }
}

class LibraryPage extends StatelessWidget {
  const LibraryPage({super.key, required this.history});
  final List<String> history;

  @override
  Widget build(BuildContext context) {
    return ListView(
      padding: _pagePadding(context),
      children: [
        const _Title('Pustaka'),
        const Padding(
          padding: EdgeInsets.only(bottom: 12),
          child: Text('Riwayat unduhan sesi ini',
              style: TextStyle(color: _muted)),
        ),
        _Card(
          padding: EdgeInsets.zero,
          child: history.isEmpty
              ? const ListTile(title: Text('Belum ada unduhan.'))
              : Column(
                  children: [
                    for (final h in history)
                      ListTile(
                        leading: const Icon(Icons.check_circle_rounded),
                        title: Text(h),
                      ),
                  ],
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
      padding: _pagePadding(context),
      children: const [
        _Title('Kamu'),
        _Card(
          padding: EdgeInsets.zero,
          child: Column(
            children: [
              ListTile(
                title: Text('Toolbox v1.1 (Flutter native)'),
                subtitle: Text('Tanpa WebView, tanpa HTML. UI digambar Flutter.'),
              ),
              ListTile(
                title: Text('Geser navbar untuk pindah menu'),
                subtitle: Text('Scroll turun: navbar mengecil. Tap untuk membesar.'),
              ),
            ],
          ),
        ),
      ],
    );
  }
}

// ---------------------------------------------------------------------------
// TikTok downloader (API tikwm, sama seperti versi HTML)
// ---------------------------------------------------------------------------

class TikTokCard extends StatefulWidget {
  const TikTokCard({super.key, required this.onSaved});
  final void Function(String name) onSaved;

  @override
  State<TikTokCard> createState() => _TikTokCardState();
}

class _TikTokCardState extends State<TikTokCard> {
  final _url = TextEditingController();
  Map<String, dynamic>? _d;
  bool _busy = false;
  String _status = '';
  int _mode = 0; // 0 = video, 1 = musik
  int _wm = 0; // 0 = tanpa watermark, 1 = dengan watermark

  @override
  void dispose() {
    _url.dispose();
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
      _busy = true;
      _status = 'Mengambil data...';
      _d = null;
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
      setState(() {
        _d = j['data'] as Map<String, dynamic>;
        _status = '';
      });
    } catch (e) {
      setState(() => _status = 'Gagal: $e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<File> _fetchTo(String url, String name) async {
    final res =
        await http.get(Uri.parse(url)).timeout(const Duration(minutes: 3));
    if (res.statusCode != 200) throw Exception('HTTP ${res.statusCode}');
    final dir = await getTemporaryDirectory();
    final f = File('${dir.path}/$name');
    await f.writeAsBytes(res.bodyBytes);
    return f;
  }

  Future<void> _download() async {
    final d = _d;
    if (d == null) return;
    final id = (d['id'] ?? DateTime.now().millisecondsSinceEpoch).toString();
    setState(() => _busy = true);
    try {
      if (_mode == 1) {
        // Musik: buka lewat browser, browser yang menyimpannya ke Download.
        setState(() => _status = 'Membuka musik...');
        final ok = await launchUrl(Uri.parse(_abs(d['music'])),
            mode: LaunchMode.externalApplication);
        if (!ok) throw Exception('Tidak bisa membuka link musik');
        widget.onSaved('tiktok-$id.mp3');
        setState(() => _status = 'Musik dibuka di browser ✓');
      } else {
        setState(() => _status = 'Mengunduh video...');
        final src =
            _wm == 1 ? _abs(d['wmplay']) : _abs(d['hdplay'] ?? d['play']);
        final f = await _fetchTo(src, 'tiktok-$id.mp4');
        if (!await Gal.hasAccess()) await Gal.requestAccess();
        await Gal.putVideo(f.path);
        widget.onSaved('tiktok-$id.mp4');
        setState(() => _status = 'Tersimpan di Galeri ✓');
      }
    } catch (e) {
      setState(() => _status = 'Gagal: $e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final d = _d;
    final author = (d?['author'] as Map<String, dynamic>?)?['unique_id'] ?? '';

    return _Card(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const Row(
            children: [
              Icon(Icons.music_note_rounded, size: 28),
              SizedBox(width: 12),
              Expanded(
                child: Text('TikTok Downloader',
                    style:
                        TextStyle(fontSize: 17, fontWeight: FontWeight.w700)),
              ),
            ],
          ),
          const SizedBox(height: 14),
          TextField(
            controller: _url,
            enabled: !_busy,
            decoration: InputDecoration(
              hintText: 'Tempel link TikTok di sini',
              filled: true,
              fillColor: const Color(0xFF1F2229),
              border: OutlineInputBorder(
                borderRadius: BorderRadius.circular(18),
                borderSide: BorderSide.none,
              ),
            ),
          ),
          const SizedBox(height: 10),
          FilledButton(
            onPressed: _busy ? null : _check,
            child: const Text('Cek Link'),
          ),
          if (_busy) ...[
            const SizedBox(height: 12),
            const LinearProgressIndicator(),
          ],
          if (_status.isNotEmpty) ...[
            const SizedBox(height: 10),
            Text(_status, style: const TextStyle(color: _muted)),
          ],
          if (d != null) ...[
            const SizedBox(height: 14),
            ClipRRect(
              borderRadius: BorderRadius.circular(18),
              child: Image.network(
                _abs(d['cover']),
                height: 180,
                fit: BoxFit.cover,
                errorBuilder: (_, __, ___) => const SizedBox(height: 60),
              ),
            ),
            const SizedBox(height: 8),
            Text(
              '${(d['title'] ?? '(tanpa judul)')} — @$author',
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(color: _muted),
            ),
            const SizedBox(height: 14),
            SegmentedButton<int>(
              segments: const [
                ButtonSegment(value: 0, label: Text('Video')),
                ButtonSegment(value: 1, label: Text('Musik')),
              ],
              selected: {_mode},
              onSelectionChanged: (v) => setState(() => _mode = v.first),
            ),
            if (_mode == 0) ...[
              const SizedBox(height: 10),
              SegmentedButton<int>(
                segments: const [
                  ButtonSegment(value: 0, label: Text('Tanpa watermark')),
                  ButtonSegment(value: 1, label: Text('Watermark')),
                ],
                selected: {_wm},
                onSelectionChanged: (v) => setState(() => _wm = v.first),
              ),
            ],
            const SizedBox(height: 14),
            FilledButton.icon(
              onPressed: _busy ? null : _download,
              icon: const Icon(Icons.download_rounded),
              label: const Text('Download'),
            ),
          ],
        ],
      ),
    );
  }
}
