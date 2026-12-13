import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:lan_scanner/lan_scanner.dart';
import 'package:network_info_plus/network_info_plus.dart';
import 'package:path_provider/path_provider.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:share_plus/share_plus.dart';

void main() => runApp(const WifiScannerApp());

class WifiScannerApp extends StatelessWidget {
  const WifiScannerApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'فاحص الشبكة',
      debugShowCheckedModeBanner: false,
      locale: const Locale('ar'),
      builder: (context, child) =>
          Directionality(textDirection: TextDirection.rtl, child: child!),
      theme: ThemeData(
        colorSchemeSeed: Colors.indigo,
        useMaterial3: true,
      ),
      home: const HomeScreen(),
    );
  }
}

class DeviceInfo {
  DeviceInfo(this.ip, {this.pingMs});

  final String ip;
  int? pingMs;
  String? name;
  String? mac;
  String? vendor;
  bool nameDone = false;
}

class HomeScreen extends StatefulWidget {
  const HomeScreen({super.key});

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> {
  final _info = NetworkInfo();
  int _tab = 0;

  // ---- الشبكة والأجهزة ----
  String? _ssid;
  String? _ip;
  String? _gateway;
  final List<DeviceInfo> _devices = [];
  bool _scanning = false;
  double _progress = 0;
  StreamSubscription<Host>? _sub;
  DateTime? _scanTime;

  // ---- اختبار السرعة ----
  bool _testing = false;
  String _phase = '';
  double? _pingMs;
  double? _jitterMs;
  double? _down;
  double? _up;

  @override
  void initState() {
    super.initState();
    _loadWifiInfo();
  }

  @override
  void dispose() {
    _sub?.cancel();
    _testing = false;
    super.dispose();
  }

  // ============================================================
  // معلومات الواي فاي
  // ============================================================
  Future<void> _loadWifiInfo() async {
    await Permission.locationWhenInUse.request();

    final ssid = await _info.getWifiName();
    final ip = await _info.getWifiIP();
    final gateway = await _info.getWifiGatewayIP();

    if (!mounted) return;
    setState(() {
      _ssid = ssid?.replaceAll('"', '');
      _ip = ip;
      _gateway = gateway;
    });
  }

  // ============================================================
  // فحص الأجهزة
  // ============================================================
  int _lastOctet(String ip) => int.tryParse(ip.split('.').last) ?? 0;

  Future<void> _startScan() async {
    if (_ip == null) {
      _showMessage('أنت غير متصل بشبكة واي فاي');
      return;
    }

    setState(() {
      _devices.clear();
      _scanning = true;
      _progress = 0;
      _scanTime = DateTime.now();
    });

    final subnet = ipToCSubnet(_ip!);
    final scanner = LanScanner();

    final stream = scanner.icmpScan(
      subnet,
      firstIP: 1,
      lastIP: 254,
      scanThreads: 20,
      progressCallback: (p) {
        if (mounted) setState(() => _progress = p);
      },
    );

    _sub = stream.listen(
      (host) {
        final d = DeviceInfo(
          host.internetAddress.address,
          pingMs: host.pingTime?.inMilliseconds,
        );
        if (mounted) {
          setState(() {
            _devices.add(d);
            _devices.sort(
                (a, b) => _lastOctet(a.ip).compareTo(_lastOctet(b.ip)));
          });
        }
        _resolveName(d);
      },
      onDone: _finishScan,
      onError: (_) {
        if (mounted) setState(() => _scanning = false);
        _showMessage('حدث خطأ أثناء الفحص');
      },
    );
  }

  void _stopScan() {
    _sub?.cancel();
    setState(() => _scanning = false);
  }

  Future<void> _finishScan() async {
    if (mounted) setState(() => _scanning = false);

    // محاولة قراءة عناوين MAC (قد يمنعها أندرويد 10 وما بعده)
    final arp = await _readArp();
    if (arp.isNotEmpty && mounted) {
      setState(() {
        for (final d in _devices) {
          d.mac = arp[d.ip];
        }
      });
    }

    // معرفة الشركة المصنّعة من عنوان MAC
    for (final d in List<DeviceInfo>.from(_devices)) {
      if (!mounted) return;
      if (d.mac != null && d.vendor == null) {
        final v = await _vendorFromMac(d.mac!);
        if (mounted) setState(() => d.vendor = v);
        await Future.delayed(const Duration(milliseconds: 1200));
      }
    }
  }

  Future<Map<String, String>> _readArp() async {
    final map = <String, String>{};
    try {
      final lines = await File('/proc/net/arp').readAsLines();
      for (final l in lines.skip(1)) {
        final p = l.trim().split(RegExp(r'\s+'));
        if (p.length >= 4 && p[3] != '00:00:00:00:00:00') {
          map[p[0]] = p[3].toUpperCase();
        }
      }
    } catch (_) {}
    return map;
  }

  Future<String?> _vendorFromMac(String mac) async {
    final first = int.tryParse(mac.substring(0, 2), radix: 16) ?? 0;
    if ((first & 2) != 0) {
      return 'عنوان عشوائي (خصوصية الجهاز)';
    }
    try {
      final c = HttpClient()..connectionTimeout = const Duration(seconds: 5);
      final req =
          await c.getUrl(Uri.parse('https://api.macvendors.com/$mac'));
      final res = await req.close().timeout(const Duration(seconds: 6));
      final body = await res.transform(utf8.decoder).join();
      c.close();
      return res.statusCode == 200 ? body.trim() : null;
    } catch (_) {
      return null;
    }
  }

  Future<void> _resolveName(DeviceInfo d) async {
    String? name = await _mdnsName(d.ip);
    if (name == null) {
      try {
        final r = await InternetAddress(d.ip)
            .reverse()
            .timeout(const Duration(seconds: 2));
        if (r.host != d.ip) name = r.host;
      } catch (_) {}
    }
    if (name != null) {
      name = name.replaceAll(RegExp(r'\.(local|lan|home)\.?$'), '');
    }
    if (!mounted) return;
    setState(() {
      d.name = name;
      d.nameDone = true;
    });
  }

  String? _guessBrand(String? name) {
    if (name == null) return null;
    final n = name.toLowerCase();
    const map = {
      'iphone': 'Apple',
      'ipad': 'Apple',
      'macbook': 'Apple',
      'imac': 'Apple',
      'apple': 'Apple',
      'galaxy': 'Samsung',
      'samsung': 'Samsung',
      'huawei': 'Huawei',
      'xiaomi': 'Xiaomi',
      'redmi': 'Xiaomi',
      'poco': 'Xiaomi',
      'oppo': 'OPPO',
      'realme': 'realme',
      'pixel': 'Google',
      'chromecast': 'Google',
      'android': 'Android',
    };
    for (final e in map.entries) {
      if (n.contains(e.key)) return e.value;
    }
    return null;
  }

  // ============================================================
  // اختبار السرعة
  // ============================================================
  Future<void> _startTest() async {
    setState(() {
      _testing = true;
      _pingMs = null;
      _jitterMs = null;
      _down = null;
      _up = null;
      _phase = 'جارٍ قياس Ping...';
    });

    await _testPing();
    if (!_testing) return;

    if (mounted) setState(() => _phase = 'جارٍ قياس سرعة التحميل...');
    await _testDownload();
    if (!_testing) return;

    if (mounted) setState(() => _phase = 'جارٍ قياس سرعة الرفع...');
    await _testUpload();

    if (mounted) {
      setState(() {
        _testing = false;
        _phase = '';
      });
    }
  }

  void _stopTest() {
    setState(() {
      _testing = false;
      _phase = '';
    });
  }

  Future<void> _testPing() async {
    final times = <double>[];
    for (var i = 0; i < 8 && _testing; i++) {
      final sw = Stopwatch()..start();
      try {
        final s = await Socket.connect('1.1.1.1', 443,
            timeout: const Duration(seconds: 2));
        sw.stop();
        s.destroy();
        times.add(sw.elapsedMicroseconds / 1000);
      } catch (_) {}
      await Future.delayed(const Duration(milliseconds: 100));
    }
    if (times.isEmpty) return;

    final avg = times.reduce((a, b) => a + b) / times.length;
    var jitter = 0.0;
    if (times.length > 1) {
      var sum = 0.0;
      for (var i = 1; i < times.length; i++) {
        sum += (times[i] - times[i - 1]).abs();
      }
      jitter = sum / (times.length - 1);
    }
    if (mounted) {
      setState(() {
        _pingMs = avg;
        _jitterMs = jitter;
      });
    }
  }

  Future<void> _testDownload() async {
    const seconds = 8;
    const maxBytes = 100000000; // سقف 100 ميغابايت
    final sw = Stopwatch()..start();
    var total = 0;
    final clients = <HttpClient>[];

    Future<void> worker() async {
      final c = HttpClient()..connectionTimeout = const Duration(seconds: 8);
      clients.add(c);
      try {
        while (sw.elapsed.inSeconds < seconds && _testing && total < maxBytes) {
          final req = await c.getUrl(
              Uri.parse('https://speed.cloudflare.com/__down?bytes=25000000'));
          final res = await req.close();
          await for (final chunk in res) {
            total += chunk.length;
            if (sw.elapsed.inSeconds >= seconds ||
                !_testing ||
                total >= maxBytes) {
              break;
            }
          }
        }
      } catch (_) {}
    }

    final ticker = Timer.periodic(const Duration(milliseconds: 300), (_) {
      final s = sw.elapsedMilliseconds / 1000;
      if (s > 0 && mounted) setState(() => _down = total * 8 / s / 1e6);
    });

    await Future.wait(List.generate(4, (_) => worker()));
    ticker.cancel();
    for (final c in clients) {
      c.close(force: true);
    }
    final s = sw.elapsedMilliseconds / 1000;
    if (s > 0 && total > 0 && mounted) {
      setState(() => _down = total * 8 / s / 1e6);
    }
  }

  Future<void> _testUpload() async {
    const seconds = 8;
    const maxBytes = 50000000; // سقف 50 ميغابايت
    final sw = Stopwatch()..start();
    var total = 0;
    final data = Uint8List(1000000);
    final clients = <HttpClient>[];

    Future<void> worker() async {
      final c = HttpClient()..connectionTimeout = const Duration(seconds: 8);
      clients.add(c);
      try {
        while (sw.elapsed.inSeconds < seconds && _testing && total < maxBytes) {
          final req =
              await c.postUrl(Uri.parse('https://speed.cloudflare.com/__up'));
          req.headers.contentType = ContentType.binary;
          req.contentLength = data.length;
          req.add(data);
          final res = await req.close();
          await res.drain<void>();
          total += data.length;
        }
      } catch (_) {}
    }

    final ticker = Timer.periodic(const Duration(milliseconds: 300), (_) {
      final s = sw.elapsedMilliseconds / 1000;
      if (s > 0 && mounted) setState(() => _up = total * 8 / s / 1e6);
    });

    await Future.wait(List.generate(3, (_) => worker()));
    ticker.cancel();
    for (final c in clients) {
      c.close(force: true);
    }
    final s = sw.elapsedMilliseconds / 1000;
    if (s > 0 && total > 0 && mounted) {
      setState(() => _up = total * 8 / s / 1e6);
    }
  }

  // ============================================================
  // التقرير والحفظ والمشاركة
  // ============================================================
  String _two(int n) => n.toString().padLeft(2, '0');

  String _fmt(DateTime t) =>
      '${t.year}-${_two(t.month)}-${_two(t.day)} ${_two(t.hour)}:${_two(t.minute)}';

  String _buildReport() {
    final b = StringBuffer();
    final t = _scanTime ?? DateTime.now();
    b.writeln('نتيجة فحص الشبكة');
    b.writeln('التاريخ: ${_fmt(t)}');
    b.writeln('الشبكة: ${_ssid ?? "غير معروف"}');
    b.writeln('عنوان IP: ${_ip ?? "-"}');
    b.writeln('عنوان الراوتر: ${_gateway ?? "-"}');

    if (_devices.isNotEmpty) {
      b.writeln('');
      b.writeln('الأجهزة المتصلة: ${_devices.length}');
      for (final d in _devices) {
        final role = d.ip == _gateway
            ? 'الراوتر'
            : d.ip == _ip
                ? 'هذا الجهاز'
                : (d.name ?? 'جهاز غير معروف');
        final vendor = d.vendor ?? _guessBrand(d.name);
        final parts = <String>[d.ip, role];
        if (d.mac != null) parts.add('MAC: ${d.mac}');
        if (vendor != null) parts.add('الشركة: $vendor');
        b.writeln('- ${parts.join(' | ')}');
      }
    }

    if (_down != null || _up != null || _pingMs != null) {
      b.writeln('');
      b.writeln('اختبار السرعة:');
      if (_down != null) b.writeln('التحميل: ${_down!.toStringAsFixed(1)} Mbps');
      if (_up != null) b.writeln('الرفع: ${_up!.toStringAsFixed(1)} Mbps');
      if (_pingMs != null) {
        b.writeln('Ping: ${_pingMs!.toStringAsFixed(0)} ms');
      }
      if (_jitterMs != null) {
        b.writeln('Jitter: ${_jitterMs!.toStringAsFixed(1)} ms');
      }
    }
    return b.toString();
  }

  bool get _hasResults =>
      _devices.isNotEmpty || _down != null || _up != null || _pingMs != null;

  Future<void> _share() async {
    if (!_hasResults) {
      _showMessage('ابدأ الفحص أو اختبار السرعة أولاً');
      return;
    }
    await Share.share(_buildReport(), subject: 'نتيجة فحص الشبكة');
  }

  Future<void> _save() async {
    if (!_hasResults) {
      _showMessage('ابدأ الفحص أو اختبار السرعة أولاً');
      return;
    }
    try {
      final dir = await getApplicationDocumentsDirectory();
      final folder = Directory('${dir.path}/scans');
      if (!await folder.exists()) await folder.create(recursive: true);
      final now = DateTime.now();
      final name =
          'scan_${now.year}-${_two(now.month)}-${_two(now.day)}_${_two(now.hour)}-${_two(now.minute)}-${_two(now.second)}.txt';
      await File('${folder.path}/$name').writeAsString(_buildReport());
      _showMessage('تم الحفظ. تجدها في زر "السجل"');
    } catch (_) {
      _showMessage('تعذّر الحفظ');
    }
  }

  Future<void> _showHistory() async {
    final dir = await getApplicationDocumentsDirectory();
    final folder = Directory('${dir.path}/scans');
    var files = <File>[];
    if (await folder.exists()) {
      files = folder.listSync().whereType<File>().toList()
        ..sort((a, b) => b.path.compareTo(a.path));
    }
    if (!mounted) return;
    if (files.isEmpty) {
      _showMessage('لا توجد نتائج محفوظة بعد');
      return;
    }
    showModalBottomSheet(
      context: context,
      builder: (ctx) => ListView(
        children: [
          for (final f in files)
            ListTile(
              leading: const Icon(Icons.description_outlined),
              title: Text(f.path.split('/').last,
                  style: const TextStyle(fontSize: 14)),
              onTap: () {
                Navigator.pop(ctx);
                _openSaved(f);
              },
            ),
        ],
      ),
    );
  }

  Future<void> _openSaved(File f) async {
    final text = await f.readAsString();
    if (!mounted) return;
    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        title:
            Text(f.path.split('/').last, style: const TextStyle(fontSize: 13)),
        content: SingleChildScrollView(child: SelectableText(text)),
        actions: [
          TextButton(
            onPressed: () async {
              await Share.shareXFiles([XFile(f.path)]);
            },
            child: const Text('مشاركة'),
          ),
          TextButton(
            onPressed: () async {
              await f.delete();
              if (ctx.mounted) Navigator.pop(ctx);
            },
            child: const Text('حذف'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('إغلاق'),
          ),
        ],
      ),
    );
  }

  void _showMessage(String text) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(text)));
  }

  // ============================================================
  // الواجهة
  // ============================================================
  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: Text(_tab == 0 ? 'فاحص الشبكة' : 'اختبار السرعة'),
        actions: [
          IconButton(
            tooltip: 'تحديث معلومات الشبكة',
            icon: const Icon(Icons.refresh),
            onPressed: _loadWifiInfo,
          ),
        ],
      ),
      body: IndexedStack(
        index: _tab,
        children: [_devicesView(), _speedView()],
      ),
      bottomNavigationBar: NavigationBar(
        selectedIndex: _tab,
        onDestinationSelected: (i) => setState(() => _tab = i),
        destinations: const [
          NavigationDestination(icon: Icon(Icons.devices), label: 'الأجهزة'),
          NavigationDestination(icon: Icon(Icons.speed), label: 'السرعة'),
        ],
      ),
    );
  }

  Widget _actionButtons() {
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
      child: Row(
        children: [
          Expanded(
            child: OutlinedButton.icon(
              onPressed: _save,
              icon: const Icon(Icons.save_alt),
              label: const Text('حفظ'),
            ),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: OutlinedButton.icon(
              onPressed: _share,
              icon: const Icon(Icons.share),
              label: const Text('مشاركة'),
            ),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: OutlinedButton.icon(
              onPressed: _showHistory,
              icon: const Icon(Icons.history),
              label: const Text('السجل'),
            ),
          ),
        ],
      ),
    );
  }

  Widget _devicesView() {
    final noMac =
        !_scanning && _devices.isNotEmpty && _devices.every((d) => d.mac == null);

    return Column(
      children: [
        _WifiInfoCard(ssid: _ssid, ip: _ip, gateway: _gateway),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16),
          child: Row(
            children: [
              Expanded(
                child: FilledButton.icon(
                  onPressed: _scanning ? _stopScan : _startScan,
                  icon: Icon(_scanning ? Icons.stop : Icons.radar),
                  label: Text(_scanning ? 'إيقاف الفحص' : 'ابدأ فحص الأجهزة'),
                ),
              ),
            ],
          ),
        ),
        _actionButtons(),
        if (_scanning)
          Padding(
            padding: const EdgeInsets.all(16),
            child: LinearProgressIndicator(value: _progress),
          ),
        Padding(
          padding: const EdgeInsets.all(16),
          child: Align(
            alignment: Alignment.centerRight,
            child: Text(
              'الأجهزة المتصلة: ${_devices.length}',
              style: Theme.of(context).textTheme.titleMedium,
            ),
          ),
        ),
        if (noMac)
          const Padding(
            padding: EdgeInsets.fromLTRB(16, 0, 16, 8),
            child: Text(
              'ملاحظة: أندرويد 10 وما بعده يمنع قراءة عناوين MAC، لذلك قد لا تظهر '
              'الشركة المصنّعة. أسماء الأجهزة تظهر فقط إذا أعلن الجهاز عن اسمه.',
              style: TextStyle(fontSize: 12),
            ),
          ),
        Expanded(
          child: _devices.isEmpty
              ? Center(
                  child: Text(
                    _scanning ? 'جارٍ البحث...' : 'اضغط ابدأ الفحص',
                    style: Theme.of(context).textTheme.bodyLarge,
                  ),
                )
              : ListView.separated(
                  itemCount: _devices.length,
                  separatorBuilder: (_, __) => const Divider(height: 1),
                  itemBuilder: (context, i) => _deviceTile(_devices[i]),
                ),
        ),
      ],
    );
  }

  Widget _deviceTile(DeviceInfo d) {
    final isMe = d.ip == _ip;
    final isRouter = d.ip == _gateway;

    String title;
    if (isRouter) {
      title = d.name != null ? 'الراوتر (${d.name})' : 'الراوتر';
    } else if (isMe) {
      title = 'هذا الجهاز';
    } else {
      title = d.name ?? 'جهاز غير معروف';
    }

    final vendor = d.vendor ?? _guessBrand(d.name);
    final lines = <String>[d.ip];
    if (d.mac != null) lines.add('MAC: ${d.mac}');
    if (vendor != null) lines.add('الشركة: $vendor');

    return ListTile(
      leading: Icon(
        isRouter
            ? Icons.router
            : isMe
                ? Icons.smartphone
                : Icons.devices_other,
      ),
      title: Text(title),
      subtitle: Text(lines.join('\n')),
      isThreeLine: lines.length > 2,
      trailing: Text(d.pingMs != null ? '${d.pingMs} ms' : ''),
    );
  }

  Widget _speedView() {
    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        FilledButton.icon(
          onPressed: _testing ? _stopTest : _startTest,
          icon: Icon(_testing ? Icons.stop : Icons.play_arrow),
          label: Text(_testing ? 'إيقاف الاختبار' : 'ابدأ اختبار السرعة'),
        ),
        if (_testing)
          Padding(
            padding: const EdgeInsets.only(top: 16),
            child: Column(
              children: [
                const LinearProgressIndicator(),
                const SizedBox(height: 8),
                Text(_phase),
              ],
            ),
          ),
        const SizedBox(height: 16),
        _metricCard(Icons.arrow_downward, 'التحميل', _down, 'Mbps'),
        _metricCard(Icons.arrow_upward, 'الرفع', _up, 'Mbps'),
        _metricCard(
          Icons.network_ping,
          'Ping',
          _pingMs,
          'ms',
          extra: _jitterMs != null
              ? 'Jitter: ${_jitterMs!.toStringAsFixed(1)} ms'
              : null,
        ),
        const SizedBox(height: 8),
        const Text(
          'يعتمد الاختبار على خوادم Cloudflare، وقد يستهلك حتى 150 ميغابايت. '
          'انتبه إن كنت على بيانات الجوال.',
          style: TextStyle(fontSize: 12),
        ),
        _actionButtons(),
      ],
    );
  }

  Widget _metricCard(IconData icon, String label, double? value, String unit,
      {String? extra}) {
    final text = value == null
        ? '—'
        : '${value.toStringAsFixed(value >= 100 ? 0 : 1)} $unit';
    return Card(
      child: ListTile(
        leading: Icon(icon, size: 30),
        title: Text(label),
        subtitle: extra != null ? Text(extra) : null,
        trailing: Text(
          text,
          style: const TextStyle(fontSize: 20, fontWeight: FontWeight.bold),
        ),
      ),
    );
  }
}

class _WifiInfoCard extends StatelessWidget {
  const _WifiInfoCard({this.ssid, this.ip, this.gateway});

  final String? ssid;
  final String? ip;
  final String? gateway;

  @override
  Widget build(BuildContext context) {
    return Card(
      margin: const EdgeInsets.all(16),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          children: [
            _row(Icons.wifi, 'الشبكة', ssid ?? 'غير معروف'),
            const SizedBox(height: 8),
            _row(Icons.phone_android, 'عنوان IP', ip ?? '-'),
            const SizedBox(height: 8),
            _row(Icons.router, 'عنوان الراوتر', gateway ?? '-'),
          ],
        ),
      ),
    );
  }

  Widget _row(IconData icon, String label, String value) {
    return Row(
      children: [
        Icon(icon, size: 20),
        const SizedBox(width: 8),
        Text('$label: '),
        Expanded(
          child: Text(
            value,
            style: const TextStyle(fontWeight: FontWeight.bold),
          ),
        ),
      ],
    );
  }
}

// ============================================================
// استعلام mDNS لمعرفة اسم الجهاز (يعمل مع أجهزة Apple والتلفزيونات
// والطابعات وكثير من الأجهزة الذكية)
// ============================================================
Future<String?> _mdnsName(String ip) async {
  RawDatagramSocket? socket;
  try {
    final s = await RawDatagramSocket.bind(InternetAddress.anyIPv4, 0);
    socket = s;

    final bytes = <int>[0, 0, 0, 0, 0, 1, 0, 0, 0, 0, 0, 0];
    final labels = [...ip.split('.').reversed, 'in-addr', 'arpa'];
    for (final l in labels) {
      bytes.add(l.length);
      bytes.addAll(l.codeUnits);
    }
    bytes.add(0);
    bytes.addAll([0, 12, 0, 1]); // PTR, IN

    final completer = Completer<String?>();
    final sub = s.listen((event) {
      if (event == RawSocketEvent.read) {
        final dg = s.receive();
        if (dg != null && !completer.isCompleted) {
          completer.complete(_parsePtr(dg.data));
        }
      }
    });

    s.send(Uint8List.fromList(bytes), InternetAddress(ip), 5353);

    final result = await completer.future
        .timeout(const Duration(milliseconds: 1500), onTimeout: () => null);
    await sub.cancel();
    return result;
  } catch (_) {
    return null;
  } finally {
    socket?.close();
  }
}

String? _parsePtr(List<int> d) {
  if (d.length < 12) return null;
  final qd = (d[4] << 8) | d[5];
  final an = (d[6] << 8) | d[7];
  if (an == 0) return null;

  var pos = 12;
  for (var i = 0; i < qd; i++) {
    pos = _skipName(d, pos) + 4;
  }
  for (var i = 0; i < an; i++) {
    pos = _skipName(d, pos);
    if (pos + 10 > d.length) return null;
    final type = (d[pos] << 8) | d[pos + 1];
    final rdlen = (d[pos + 8] << 8) | d[pos + 9];
    pos += 10;
    if (type == 12) {
      final n = _readName(d, pos);
      return n.isEmpty ? null : n;
    }
    pos += rdlen;
  }
  return null;
}

int _skipName(List<int> d, int pos) {
  while (pos < d.length) {
    final len = d[pos];
    if (len == 0) return pos + 1;
    if ((len & 0xC0) == 0xC0) return pos + 2;
    pos += len + 1;
  }
  return pos;
}

String _readName(List<int> d, int start) {
  final parts = <String>[];
  var pos = start;
  var jumps = 0;
  while (pos < d.length && jumps < 10) {
    final len = d[pos];
    if (len == 0) break;
    if ((len & 0xC0) == 0xC0) {
      if (pos + 1 >= d.length) break;
      pos = ((len & 0x3F) << 8) | d[pos + 1];
      jumps++;
      continue;
    }
    if (pos + 1 + len > d.length) break;
    parts.add(utf8.decode(d.sublist(pos + 1, pos + 1 + len),
        allowMalformed: true));
    pos += len + 1;
  }
  return parts.join('.');
}
