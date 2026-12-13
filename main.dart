import 'dart:async';
import 'package:flutter/material.dart';
import 'package:lan_scanner/lan_scanner.dart';
import 'package:network_info_plus/network_info_plus.dart';
import 'package:permission_handler/permission_handler.dart';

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

class HomeScreen extends StatefulWidget {
  const HomeScreen({super.key});

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> {
  final _info = NetworkInfo();

  String? _ssid;
  String? _ip;
  String? _gateway;

  final List<Host> _devices = [];
  bool _scanning = false;
  double _progress = 0;
  StreamSubscription<Host>? _sub;

  @override
  void initState() {
    super.initState();
    _loadWifiInfo();
  }

  @override
  void dispose() {
    _sub?.cancel();
    super.dispose();
  }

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

  Future<void> _startScan() async {
    if (_ip == null) {
      _showMessage('أنت غير متصل بشبكة واي فاي');
      return;
    }

    setState(() {
      _devices.clear();
      _scanning = true;
      _progress = 0;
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
        if (mounted) setState(() => _devices.add(host));
      },
      onDone: () {
        if (mounted) setState(() => _scanning = false);
      },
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

  void _showMessage(String text) {
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(text)));
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('فاحص الشبكة'),
        actions: [
          IconButton(
            tooltip: 'تحديث',
            icon: const Icon(Icons.refresh),
            onPressed: _loadWifiInfo,
          ),
        ],
      ),
      body: Column(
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
                    itemBuilder: (context, i) {
                      final host = _devices[i];
                      final ip = host.internetAddress.address;
                      final isMe = ip == _ip;
                      final isRouter = ip == _gateway;
                      return ListTile(
                        leading: Icon(
                          isRouter
                              ? Icons.router
                              : isMe
                                  ? Icons.smartphone
                                  : Icons.devices_other,
                        ),
                        title: Text(ip),
                        subtitle: Text(
                          isRouter
                              ? 'الراوتر'
                              : isMe
                                  ? 'هذا الجهاز'
                                  : 'جهاز آخر',
                        ),
                        trailing: Text(
                          host.pingTime != null
                              ? '${host.pingTime!.inMilliseconds} ms'
                              : '',
                        ),
                      );
                    },
                  ),
          ),
        ],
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
