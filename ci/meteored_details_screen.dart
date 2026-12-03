import 'dart:convert';
import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../core/theme/app_theme.dart';
import '../providers/weather_controller.dart';
import 'weather_home_screen.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:http/http.dart' as http;
import 'package:latlong2/latlong.dart';
import 'package:geolocator/geolocator.dart';
import 'package:geocoding/geocoding.dart' as geo;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shamsi_date/shamsi_date.dart';

class MeteoredDetailsScreen extends ConsumerStatefulWidget {
  const MeteoredDetailsScreen({super.key});
  @override
  ConsumerState<MeteoredDetailsScreen> createState() => _MeteoredDetailsScreenState();
}

class _MeteoredDetailsScreenState extends ConsumerState<MeteoredDetailsScreen> with WidgetsBindingObserver {
  static const blue = Color(0xff24358b);
  double lat = 0, lon = 0;
  String city = 'انتخاب موقعیت';
  bool hasLocation = false, locating = false, cached = false;
  bool followGps = true, locationFresh = false;
  String? areaDetail;
  DateTime? lastGpsAttempt;
  double? accuracy;
  DateTime? updated;
  String? locationNote;
  int generation = 0;
  Map<String, dynamic>? weather, air;
  String? radar, error;
  bool busy = true, layer = true;
  int tab = 0;
  final MapController _mapController = MapController();
  bool _mapReady = false, _confirming = false;
  LatLng? _pendingPoint, _gpsPoint;
  double? _gpsAccuracy;
  DateTime? _gpsTime, _radarTime;
  String locationSource = 'gps';
  bool _radarLoading = false;

  void _centerMap(LatLng point, {double zoom = 13}) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_mapReady) return;
      _mapController.move(point, zoom);
    });
  }

  String _coordinates(LatLng p) => fa(p.latitude.toStringAsFixed(5)) + ' ، ' + fa(p.longitude.toStringAsFixed(5));

  @override
  void initState() { super.initState(); WidgetsBinding.instance.addObserver(this); _restore(); }

  @override
  void dispose() { WidgetsBinding.instance.removeObserver(this); _mapController.dispose(); super.dispose(); }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed && followGps && !busy && !locating && !_confirming && _pendingPoint == null &&
        (lastGpsAttempt == null || DateTime.now().difference(lastGpsAttempt!) > const Duration(minutes: 2))) {
      _gps(requestPermission: false);
    }
  }

  Future<void> _restore() async {
    final p = await SharedPreferences.getInstance();
    if (!mounted) return;
    final a = p.getDouble('meteored_lat');
    final b = p.getDouble('meteored_lon');
    final oldLat = p.getDouble('saved_latitude');
    final oldLon = p.getDouble('saved_longitude');
    // Old releases silently saved Tehran even without a user selection.
    final selected = p.getBool('meteored_location_selected') ?? false;
    setState(() {
      followGps = !selected || (p.getBool('meteored_follow_gps') ?? true);
      locationSource = p.getString('meteored_location_source') ?? (followGps ? 'gps' : 'city');
      final ga = p.getDouble('dashboard_gps_lat'), gb = p.getDouble('dashboard_gps_lon');
      if (ga != null && gb != null) {
        _gpsPoint = LatLng(ga, gb);
        _gpsAccuracy = p.getDouble('dashboard_gps_accuracy');
        _gpsTime = DateTime.tryParse(p.getString('dashboard_gps_time') ?? '');
      }
      hasLocation = selected && a != null && b != null;
      if (hasLocation) {
        lat = a!; lon = b!;
        city = p.getString('meteored_city') ?? 'موقعیت ذخیره‌شده';
        accuracy = p.getDouble('meteored_accuracy');
        areaDetail = p.getString('meteored_area_detail');
        updated = DateTime.tryParse(p.getString('meteored_updated') ?? '');
        final raw = p.getString('meteored_weather');
        if (raw != null) {
          try { weather = jsonDecode(raw) as Map<String, dynamic>; cached = true; } catch (_) {}
        }
      }
      if (!hasLocation && oldLat != null && oldLon != null) {
        lat = oldLat; lon = oldLon; hasLocation = true;
        city = 'مختصات ذخیره‌شده';
      }
      busy = false;
    });
    if (hasLocation) _centerMap(LatLng(lat, lon));
    final permission = await Geolocator.checkPermission();
    if (!mounted) return;
    if (permission == LocationPermission.always || permission == LocationPermission.whileInUse) {
      // Retain a manually selected city until the user explicitly chooses GPS.
      if (followGps) {
        await _gps(requestPermission: false);
        return;
      }
    }
    if (followGps && permission == LocationPermission.denied &&
        !(p.getBool('dashboard_gps_permission_attempted') ?? false) &&
        await Geolocator.isLocationServiceEnabled()) {
      await p.setBool('dashboard_gps_permission_attempted', true);
      if (mounted) await _gps();
      return;
    }
    if (hasLocation) await _load();
    else if (mounted) setState(() => locationNote = 'برای شروع، موقعیت فعلی، نقشه یا شهر دلخواه را انتخاب کنید.');
  }

  Future<Map<String, dynamic>> _get(Uri url) async {
    final r = await http.get(url).timeout(const Duration(seconds: 15));
    if (r.statusCode != 200) throw Exception('سرویس در دسترس نیست');
    final data = jsonDecode(utf8.decode(r.bodyBytes));
    if (data is! Map<String, dynamic> || data['error'] == true) {
      throw Exception('داده نامعتبر است');
    }
    return data;
  }

  Future<void> _load() async {
    if (!mounted || !hasLocation) return;
    final request = ++generation;
    final requestLat = lat, requestLon = lon;
    setState(() { busy = true; error = null; });
    try {
      final w = await _get(Uri.https('api.open-meteo.com', '/v1/forecast', {
        'latitude': requestLat.toString(), 'longitude': requestLon.toString(),
        'timezone': 'auto', 'forecast_days': '14',
        'current': 'temperature_2m,apparent_temperature,relative_humidity_2m,weather_code,wind_speed_10m,wind_direction_10m,is_day',
        'hourly': 'temperature_2m,precipitation_probability,weather_code',
        'daily': 'weather_code,temperature_2m_max,temperature_2m_min,precipitation_probability_max,wind_speed_10m_max,uv_index_max,sunrise,sunset',
      }));
      if (!mounted || request != generation) return;
      final p = await SharedPreferences.getInstance();
      if (!mounted || request != generation) return;
      final stamp = DateTime.now();
      await p.setString('meteored_weather', jsonEncode(w));
      await p.setString('meteored_updated', stamp.toIso8601String());
      await p.setBool('meteored_location_selected', true);
      await p.setString('meteored_city', city);
      await p.setDouble('meteored_lat', lat);
      await p.setDouble('meteored_lon', lon);
      if (mounted && request == generation) setState(() { weather = w; cached = false; updated = stamp; });
      // Forecast is displayed immediately; secondary services do not block location selection.
      unawaited(_loadAir(request, requestLat, requestLon));
      unawaited(_loadRadar());
    } catch (e) {
      if (mounted && request == generation) setState(() { error = 'به‌روزرسانی انجام نشد؛ اتصال اینترنت را بررسی کنید.'; cached = weather != null; });
    } finally {
      if (mounted && request == generation) setState(() => busy = false);
    }
  }

  Future<void> _loadAir(int request, double a, double b) async {
    try {
      final result = await _get(Uri.https('air-quality-api.open-meteo.com', '/v1/air-quality', {
        'latitude': a.toString(), 'longitude': b.toString(),
        'timezone': 'auto', 'current': 'us_aqi,pm2_5,pm10',
      }));
      if (mounted && request == generation) setState(() => air = result);
    } catch (_) {}
  }

  Future<void> _loadRadar() async {
    if (!mounted || _radarLoading) return;
    if (_radarTime != null && DateTime.now().difference(_radarTime!) < const Duration(minutes: 5)) return;
    setState(() => _radarLoading = true);
    try {
      final r = await _get(Uri.https('api.rainviewer.com', '/public/weather-maps.json'));
      final past = (r['radar'] as Map<String, dynamic>?)?['past'] as List<dynamic>?;
      if (past != null && past.isNotEmpty) {
        final f = past.last as Map<String, dynamic>;
        final stamp = f['time'];
        if (mounted) setState(() {
          radar = r['host'].toString() + f['path'].toString() + '/256/{z}/{x}/{y}/2/1_1.png';
          _radarTime = stamp is num ? DateTime.fromMillisecondsSinceEpoch(stamp.toInt()*1000) : null;
        });
      }
    } catch (_) {} finally {
      if (mounted) setState(() => _radarLoading = false);
    }
  }

  Future<void> _select(double a, double b, String name, {required bool gps, double? meters, String? detail, String source = 'city', bool recenter = true}) async {
    if (!mounted) return;
    ++generation;
    final changed = !hasLocation || lat != a || lon != b;
    setState(() {
      lat = a; lon = b; city = name; hasLocation = true; accuracy = meters;
      followGps = gps; locationFresh = gps; areaDetail = detail;
      locationSource = gps ? 'gps' : source;
      _pendingPoint = null;
      if (gps) {
        _gpsPoint = LatLng(a,b); _gpsAccuracy = meters; _gpsTime = DateTime.now();
      }
      busy = true;
      if (changed) { weather = null; air = null; updated = null; cached = false; }
      error = null;
    });
    if (recenter) _centerMap(LatLng(a,b));
    final p = await SharedPreferences.getInstance();
    // Never associate the old city's cache with the new coordinates.
    if (changed) {
      await p.remove('meteored_weather');
      await p.remove('meteored_updated');
    }
    await p.setDouble('meteored_lat', a);
    await p.setDouble('meteored_lon', b);
    await p.setString('meteored_city', name);
    await p.setBool('meteored_location_selected', true);
    await p.setBool('meteored_follow_gps', gps);
    await p.setString('meteored_location_source', locationSource);
    if (gps) {
      await p.setDouble('dashboard_gps_lat', a);
      await p.setDouble('dashboard_gps_lon', b);
      if (meters != null) await p.setDouble('dashboard_gps_accuracy', meters);
      await p.setString('dashboard_gps_time', _gpsTime!.toIso8601String());
    }
    await p.setDouble('saved_latitude', a);
    await p.setDouble('saved_longitude', b);
    if (detail != null) { await p.setString('meteored_area_detail', detail); }
    else { await p.remove('meteored_area_detail'); }
    if (meters != null) { await p.setDouble('meteored_accuracy', meters); }
    else { await p.remove('meteored_accuracy'); }
    await _load();
  }

  Future<void> _gps({bool requestPermission = true}) async {
    if (locating || busy || _confirming) return;
    setState(() { locating = true; locationNote = null; lastGpsAttempt = DateTime.now(); });
    try {
      if (!await Geolocator.isLocationServiceEnabled()) throw Exception('GPS خاموش است؛ آن را در تنظیمات فعال کنید.');
      var p = await Geolocator.checkPermission();
      if (p == LocationPermission.denied && requestPermission) p = await Geolocator.requestPermission();
      if (p == LocationPermission.denied || p == LocationPermission.deniedForever) {
        throw Exception('مجوز مکان داده نشده است؛ از تنظیمات یا جستجوی شهر استفاده کنید.');
      }
      final v = await Geolocator.getCurrentPosition(locationSettings: const LocationSettings(
        accuracy: LocationAccuracy.high, timeLimit: Duration(seconds: 20)));
      if (!mounted) return;
      String name = 'مختصات فعلی GPS';
      String? detail;
      bool approximate = false;
      try { approximate = await Geolocator.getLocationAccuracy() == LocationAccuracyStatus.reduced; } catch (_) {}
      try {
        await geo.setLocaleIdentifier('fa_IR');
        final places = await geo.placemarkFromCoordinates(v.latitude, v.longitude).timeout(const Duration(seconds: 5));
        if (places.isNotEmpty) {
          final place = places.first;
          final parts = <String>{};
          for (final value in [place.locality, place.subAdministrativeArea, place.administrativeArea, place.country]) {
            if (value != null && value.trim().isNotEmpty) parts.add(value.trim());
          }
          if (parts.isNotEmpty) name = parts.join('، ');
          final smaller = <String>{};
          for (final value in [place.subLocality, place.thoroughfare]) {
            if (value != null && value.trim().isNotEmpty && !parts.contains(value.trim())) smaller.add(value.trim());
          }
          if (smaller.isNotEmpty) detail = smaller.join('، ');
        }
      } catch (_) { /* Coordinates remain valid if reverse geocoding is unavailable. */ }
      if (!mounted) return;
      setState(() => locationNote = approximate || v.accuracy > 1000
        ? 'مکان تقریبی است؛ مجوز مکان دقیق و GPS را بررسی کنید.'
        : name == 'مختصات فعلی GPS' ? 'نام مکان از سرویس نقشه دریافت نشد؛ پیش‌بینی بر اساس مختصات زیر است.' : null);
      await _select(v.latitude, v.longitude, name, gps: true, meters: v.accuracy, detail: detail);
    } catch (e) {
      if (mounted) setState(() {
        locationFresh = false;
        locationNote = hasLocation
          ? 'مکان فعلی دریافت نشد؛ از موقعیت ذخیره‌شده استفاده می‌شود.'
          : 'مکان فعلی دریافت نشد؛ GPS و مجوز مکان را بررسی کنید یا شهر را جستجو کنید.';
      });
      if (hasLocation) await _load();
    } finally {
      if (mounted) setState(() => locating = false);
    }
  }

  Future<void> _search() async {
    if (busy || locating || _confirming) return;
    final input = TextEditingController();
    List<dynamic> results = [];
    final picked = await showModalBottomSheet<Map<String, dynamic>>(
      context: context, isScrollControlled: true, useSafeArea: true,
      builder: (ctx) => StatefulBuilder(builder: (context, update) => Padding(
        padding: EdgeInsets.fromLTRB(16, 18, 16, MediaQuery.of(context).viewInsets.bottom + 18),
        child: SizedBox(height: 380, child: Column(children: [
          TextField(controller: input, textInputAction: TextInputAction.search,
            decoration: const InputDecoration(labelText: 'نام شهر', prefixIcon: Icon(Icons.search)),
            onSubmitted: (q) async {
              try {
                final r = await _get(Uri.https('geocoding-api.open-meteo.com','/v1/search',
                  {'name': q, 'count': '10', 'language': 'fa', 'format': 'json'}));
                if (ctx.mounted) update(() => results = r['results'] as List<dynamic>? ?? []);
              } catch (_) { if (ctx.mounted) update(() => results = []); }
            }),
          Expanded(child: ListView.builder(itemCount: results.length,
            itemBuilder: (_, i) {
              final item = results[i] as Map<String, dynamic>;
              return ListTile(title: Text(item['name'].toString()),
                subtitle: Text([item['admin1'], item['country']].whereType<String>().join('، ')),
                onTap: () => Navigator.of(ctx).pop(item));
            })),
        ])),
      )),
    );
    input.dispose();
    if (!mounted || picked == null) return;
    setState(() => locationNote = 'موقعیت انتخاب‌شده از جستجوی شهر');
    await _select((picked['latitude'] as num).toDouble(), (picked['longitude'] as num).toDouble(),
      [picked['name'], picked['admin1']].whereType<String>().toSet().join('، '), gps: false);
  }

  static num? val(Map<String, dynamic>? obj, String key, [int? i]) {
    final v = obj?[key];
    if (i != null) return v is List && i >= 0 && i < v.length && v[i] is num ? v[i] as num : null;
    return v is num ? v : null;
  }
  static String fa(Object v) => v.toString().replaceAllMapped(
      RegExp(r'[0-9]'), (m) => '۰۱۲۳۴۵۶۷۸۹'[int.parse(m.group(0)!)]).replaceAll('.', '٫');
  static String number(num? v, {String unit = '', int decimals = 0}) =>
    v == null ? '—' : fa(v.toStringAsFixed(decimals)) + unit;
  static String shamsi(String s) {
    final d = DateTime.tryParse(s);
    if (d == null) return s;
    final j = Jalali.fromDateTime(d);
    return j.formatter.wN + ' ' + fa(j.day) + ' ' + j.formatter.mN;
  }
  static String condition(num? code) {
    if (code == null) return 'ناموجود';
    if (code == 0) return 'صاف';
    if (code == 1 || code == 2) return 'نیمه‌ابری';
    if (code == 3) return 'ابری';
    if (code == 45 || code == 48) return 'مه‌آلود';
    if (code >= 51 && code <= 57) return 'نم‌نم باران';
    if (code >= 61 && code <= 67) return 'بارانی';
    if ((code >= 71 && code <= 77) || code == 85 || code == 86) return 'برفی';
    if (code >= 80 && code <= 82) return 'رگبار';
    if (code >= 95) return 'رعد و برق';
    return 'نامشخص';
  }
  static IconData weatherIcon(num? code, {bool night = false}) {
    if (code == null) return Icons.help_outline;
    if (code == 0) return night ? Icons.nightlight_round : Icons.wb_sunny_rounded;
    if (code == 1 || code == 2) return Icons.wb_cloudy_rounded;
    if (code >= 95) return Icons.thunderstorm_rounded;
    if ((code >= 71 && code <= 77) || code == 85 || code == 86) return Icons.ac_unit_rounded;
    if ((code >= 51 && code <= 67) || (code >= 80 && code <= 82)) return Icons.water_drop_rounded;
    if (code == 45 || code == 48) return Icons.blur_on_rounded;
    return Icons.cloud_rounded;
  }
  Widget card(Widget child) => Container(
    padding: const EdgeInsets.all(14),
    margin: const EdgeInsets.symmetric(vertical: 5),
    decoration: BoxDecoration(color: Colors.white, borderRadius: BorderRadius.circular(20),
      border: Border.all(color: const Color(0xffe6e9f1))),
    child: child);
  Widget section(String title, String sub) => Padding(
    padding: const EdgeInsets.only(top: 18, bottom: 10),
    child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Text(title, style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 18)),
      Text(sub, style: const TextStyle(fontSize: 12, color: Color(0xff626d80))),
    ]));
  Widget chip(IconData icon, String text) => Container(
    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
    decoration: BoxDecoration(color: Colors.white.withAlpha(35), borderRadius: BorderRadius.circular(20)),
    child: Row(mainAxisSize: MainAxisSize.min, children: [
      Icon(icon, size: 15, color: Colors.white), const SizedBox(width: 5),
      Text(text, style: const TextStyle(color: Colors.white, fontSize: 12)),
    ]));
  String wind(num? degrees) {
    if (degrees == null) return '—';
    const directions = ['شمال','شمال شرقی','شرق','جنوب شرقی','جنوب','جنوب غربی','غرب','شمال غربی'];
    return directions[((degrees % 360) / 45).round() % 8];
  }
  Widget hero(Map<String, dynamic>? now) {
    final code = val(now, 'weather_code');
    return Container(
      padding: const EdgeInsets.all(18),
      decoration: BoxDecoration(
        gradient: const LinearGradient(begin: Alignment.topRight, end: Alignment.bottomLeft,
          colors: [Color(0xff192b86), Color(0xff4054aa)]),
        borderRadius: BorderRadius.circular(26)),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          const Icon(Icons.location_on_rounded, color: Colors.white, size: 22),
          const SizedBox(width: 6),
          Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(city, style: const TextStyle(color: Colors.white, fontSize: 17, fontWeight: FontWeight.w700)),
            if (areaDetail != null) Text(areaDetail!, style: const TextStyle(color: Colors.white70, fontSize: 13)),
            Text(followGps ? (locationFresh ? 'مختصات فعلی دستگاه' : 'آخرین موقعیت ذخیره‌شده') : (locationSource == 'map' ? 'نقطه انتخاب‌شده روی نقشه' : 'شهر انتخاب‌شده'),
              style: const TextStyle(color: Colors.white70, fontSize: 12)),
            if (hasLocation) Directionality(textDirection: TextDirection.ltr, child: Text(
              fa(lat.toStringAsFixed(5)) + ' , ' + fa(lon.toStringAsFixed(5)),
              style: const TextStyle(color: Colors.white70, fontSize: 11))),
          ])),
        ]),
        Text(updated == null ? 'زمان دریافت نامشخص' :
          (cached ? 'داده ذخیره‌شده • ' : 'آخرین دریافت • ') + fa(updated!.hour.toString().padLeft(2,'0') + ':' + updated!.minute.toString().padLeft(2,'0')),
          style: const TextStyle(color: Colors.white70, fontSize: 12)),
        const SizedBox(height: 12),
        Row(children: [
          Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(number(val(now,'temperature_2m'), unit:'°', decimals:1),
              style: const TextStyle(color: Colors.white, fontSize: 52, fontWeight: FontWeight.w700, height: 1.25)),
            Text(condition(code), style: const TextStyle(color: Colors.white, fontSize: 17)),
            Text('دمای احساسی ' + number(val(now,'apparent_temperature'), unit:'°', decimals:1),
              style: const TextStyle(color: Colors.white70, fontSize: 13)),
          ])),
          TweenAnimationBuilder<double>(tween: Tween(begin: 0.85, end: 1.0), duration: const Duration(milliseconds: 350),
            builder: (_, scale, child) => Transform.scale(scale: scale, child: child),
            child: Icon(weatherIcon(code, night: val(now,'is_day') == 0), size: 74,
              color: code == 0 && val(now,'is_day') != 0 ? const Color(0xffffd66b) : Colors.white)),
        ]),
        const SizedBox(height: 16),
        Wrap(spacing: 7, runSpacing: 7, children: [
          chip(Icons.water_drop_outlined, 'رطوبت ' + number(val(now,'relative_humidity_2m'), unit:'٪')),
          chip(Icons.air, number(val(now,'wind_speed_10m'), unit:' km/h', decimals:1)),
          chip(Icons.explore_outlined, wind(val(now,'wind_direction_10m'))),
          if (accuracy != null) chip(Icons.my_location, 'دقت تقریبی GPS ' + number(accuracy, unit:' متر')),
        ]),
      ]));
  }
  Widget hourly(Map<String,dynamic>? h, Map<String,dynamic>? now) {
    final dates = h?['time'] as List<dynamic>? ?? [];
    final current = DateTime.tryParse(now?['time']?.toString() ?? '');
    if (current == null || dates.isEmpty) return card(const Text('پیش‌بینی ساعتی در دسترس نیست'));
    final hour = DateTime(current.year,current.month,current.day,current.hour);
    final indices = <int>[];
    for (var i=0; i<dates.length && indices.length<48; i++) {
      final dt = DateTime.tryParse(dates[i].toString());
      if (dt != null && !dt.isBefore(hour)) indices.add(i);
    }
    return SizedBox(height: 143, child: ListView.separated(
      scrollDirection: Axis.horizontal, itemCount: indices.length,
      separatorBuilder: (_, _) => const SizedBox(width: 8),
      itemBuilder: (_, j) {
        final i = indices[j];
        final dt = DateTime.parse(dates[i].toString());
        final selected = dt == hour;
        final color = selected ? Colors.white : const Color(0xff243044);
        return Container(width: 83, padding: const EdgeInsets.symmetric(vertical: 11,horizontal: 5),
          decoration: BoxDecoration(color: selected ? blue : Colors.white, borderRadius: BorderRadius.circular(17),
            border: Border.all(color: selected ? blue : const Color(0xffe6e9f1))),
          child: Column(mainAxisAlignment: MainAxisAlignment.spaceBetween, children: [
            Text(fa(dt.hour.toString().padLeft(2,'0')) + ':۰۰', style: TextStyle(color:color,fontSize:12)),
            Icon(weatherIcon(val(h,'weather_code',i)), color: selected ? Colors.white : blue, size: 28),
            Text(number(val(h,'temperature_2m',i),unit:'°'),style: TextStyle(color:color,fontWeight:FontWeight.w700,fontSize:18)),
            Text(number(val(h,'precipitation_probability',i),unit:'٪'),style: TextStyle(color:color,fontSize:11)),
          ]));
      }));
  }
  Widget days() {
    final daily = weather?['daily'] as Map<String, dynamic>?;
    final now = weather?['current'] as Map<String, dynamic>?;
    final h = weather?['hourly'] as Map<String, dynamic>?;
    final dates = daily?['time'] as List<dynamic>? ?? [];
    if (!hasLocation) return Center(child: Padding(padding: const EdgeInsets.all(24),child: Column(
      mainAxisSize: MainAxisSize.min,children: [
        const Icon(Icons.location_on_outlined,size: 56,color:blue),
        const Text('هواشناسی موقعیت شما',style: TextStyle(fontSize:21,fontWeight:FontWeight.w700)),
        const SizedBox(height: 10),
        const Text('موقعیت فعلی، نقشه یا شهر موردنظر را انتخاب کنید.',textAlign:TextAlign.center),
        const SizedBox(height:16),
        FilledButton.icon(onPressed: locating ? null : () => _gps(), icon: const Icon(Icons.my_location), label: const Text('موقعیت فعلی')),
        TextButton.icon(onPressed: locating ? null : _search, icon: const Icon(Icons.search), label: const Text('جستجوی شهر')),
        TextButton.icon(onPressed: () { setState(() => tab = 1); unawaited(_loadRadar()); }, icon: const Icon(Icons.map_outlined), label: const Text('انتخاب روی نقشه')),
      ])));
    return RefreshIndicator(onRefresh: _refresh, child: ListView(
      padding: const EdgeInsets.fromLTRB(14,12,14,24),
      physics: const AlwaysScrollableScrollPhysics(),children: [
      hero(now),
      section('پیش‌بینی ساعتی', 'تا ۴۸ ساعت آینده • احتمال بارش'),
      hourly(h,now),
      section('پیش‌بینی ۶ روزه', 'بیشینه و کمینه دما'),
      if (dates.isNotEmpty) SizedBox(height: 124, child: ListView.separated(scrollDirection:Axis.horizontal,
        itemCount: dates.length < 6 ? dates.length : 6,
        separatorBuilder: (_, _) => const SizedBox(width:8),
        itemBuilder: (_, i) => Container(width: 88,padding: const EdgeInsets.all(8),
          decoration: BoxDecoration(color: Colors.white,borderRadius: BorderRadius.circular(16),border:Border.all(color:const Color(0xffe6e9f1))),
          child: Column(mainAxisAlignment:MainAxisAlignment.spaceAround,children:[
            Text(i == 0 ? 'امروز' : shamsi(dates[i].toString()).split(' ').first,style: const TextStyle(fontSize:12,fontWeight:FontWeight.w600)),
            Icon(weatherIcon(val(daily,'weather_code',i)),color:blue,size:28),
            Text(number(val(daily,'temperature_2m_max',i),unit:'°') + ' / ' + number(val(daily,'temperature_2m_min',i),unit:'°'),style:const TextStyle(fontSize:13,fontWeight:FontWeight.w600)),
            Text(number(val(daily,'precipitation_probability_max',i),unit:'٪'),style:const TextStyle(fontSize:11,color:blue)),
          ])))),
      if (dates.isNotEmpty && (val(daily,'precipitation_probability_max',0) ?? -1) >= 70)
        card(Row(children:[const Icon(Icons.umbrella_outlined,color:blue),const SizedBox(width:10),Expanded(child:Text(
          'احتمال بارش امروز: ' + number(val(daily,'precipitation_probability_max',0),unit:'٪') + ' • پیش‌بینی مدل، نه هشدار رسمی'))])),
      section('جزئیات ۱۴ روزه', 'دما، احتمال بارش و سرعت باد'),
      if (dates.isEmpty) card(const Text('داده روزانه در دسترس نیست')),
      ...List.generate(dates.length, (i) => card(Row(children: [
        Icon(weatherIcon(val(daily,'weather_code',i)),color:blue,size:26),const SizedBox(width:8),
        Expanded(child: Column(crossAxisAlignment:CrossAxisAlignment.start,children:[
          Text(shamsi(dates[i].toString()),style:const TextStyle(fontWeight:FontWeight.w600)),
          Text(condition(val(daily,'weather_code',i)),style:const TextStyle(fontSize:11,color:Color(0xff626d80))),
        ])),
        Column(crossAxisAlignment:CrossAxisAlignment.end,children:[
          Text(number(val(daily,'temperature_2m_max',i),unit:'°') + ' / ' + number(val(daily,'temperature_2m_min',i),unit:'°'),
            style:const TextStyle(fontWeight:FontWeight.w700)),
          Text('بارش ' + number(val(daily,'precipitation_probability_max',i),unit:'٪') +
            ' • باد ' + number(val(daily,'wind_speed_10m_max',i),unit:' km/h',decimals:1),style:const TextStyle(color:blue,fontSize:11)),
        ]),
      ]))),
      const Padding(padding:EdgeInsets.all(8),child:Text('منبع: Open-Meteo • پیش‌بینی مدل عددی؛ دقت مکانی پیش‌بینی با دقت GPS یکسان نیست.',
        style:TextStyle(fontSize:11,color:Color(0xff626d80)))),
    ]));
  }

  Future<void> _confirmMapPoint() async {
    final point = _pendingPoint;
    if (point == null || busy || locating || _confirming) return;
    setState(() => _confirming = true);
    try {
      String? name, detail;
      try {
        await geo.setLocaleIdentifier('fa_IR');
        final places = await geo.placemarkFromCoordinates(point.latitude,point.longitude)
          .timeout(const Duration(seconds: 5));
        if (places.isNotEmpty) {
          final place = places.first;
          final parts = <String>{};
          for (final item in [place.locality,place.subAdministrativeArea,place.administrativeArea,place.country]) {
            if (item != null && item.trim().isNotEmpty) parts.add(item.trim());
          }
          if (parts.isNotEmpty) name = parts.join('، ');
          final smaller = <String>{};
          for (final item in [place.subLocality,place.thoroughfare]) {
            if (item != null && item.trim().isNotEmpty && !parts.contains(item.trim())) smaller.add(item.trim());
          }
          if (smaller.isNotEmpty) detail = smaller.join('، ');
        }
      } catch (_) {}
      if (!mounted) return;
      if (name == null) {
        String entered = '';
        final custom = await showDialog<String>(context: context, builder: (ctx) => AlertDialog(
          title: const Text('نام نقطه انتخابی'),
          content: Column(mainAxisSize: MainAxisSize.min,children: [
            const Text('نام این مکان از سرویس دستگاه دریافت نشد. در صورت تمایل نام دلخواه را وارد کنید.'),
            Text(_coordinates(point)),
            TextField(onChanged: (value) => entered = value,
              decoration: const InputDecoration(labelText:'نام مکان (اختیاری)')),
          ]),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx),child: const Text('لغو')),
            FilledButton(onPressed: () => Navigator.pop(ctx,entered.trim()),child: const Text('تأیید')),
          ]));
        if (!mounted || custom == null) return;
        name = custom.isEmpty ? 'نقطه انتخابی روی نقشه' : custom;
        setState(() => locationNote = custom.isEmpty ? 'نام مکان در دسترس نیست؛ پیش‌بینی بر اساس مختصات است.' : 'نام مکان توسط کاربر تعیین شده است.');
      } else {
        setState(() => locationNote = null);
      }
      setState(() => tab = 0);
      await _select(point.latitude,point.longitude,name,gps:false,detail:detail,source:'map',recenter:false);
    } finally {
      if (mounted) setState(() => _confirming = false);
    }
  }

  void _pickPoint(LatLng point) {
    if (busy || locating || _confirming) return;
    setState(() => _pendingPoint = point);
  }

  void _zoomMap(double delta) {
    if (!_mapReady) return;
    final camera = _mapController.camera;
    _mapController.move(camera.center,(camera.zoom + delta).clamp(2.0,19.0).toDouble());
  }

  Widget radarMap() {
    final active = hasLocation ? LatLng(lat,lon) : null;
    final pending = _pendingPoint;
    final gps = _gpsPoint;
    final freshGps = gps != null && _gpsTime != null &&
      DateTime.now().difference(_gpsTime!) < const Duration(minutes: 5);
    final locked = busy || locating || _confirming;
    return Column(children: [
      Padding(padding: const EdgeInsets.fromLTRB(12,5,12,6),child: Column(
        crossAxisAlignment:CrossAxisAlignment.stretch,children:[
        Text(hasLocation ? city : 'نقطه موردنظر را روی نقشه انتخاب کنید',
          maxLines:2,overflow:TextOverflow.ellipsis,style:const TextStyle(fontSize:15,fontWeight:FontWeight.w700)),
        if (areaDetail != null && pending == null) Text(areaDetail!,maxLines:1,overflow:TextOverflow.ellipsis,style:const TextStyle(fontSize:12)),
        Text(pending != null ? 'نقطه پیشنهادی: ' + _coordinates(pending) :
          'روی نقشه ضربه بزنید یا نگه دارید، سپس تیک تأیید را بزنید.',
          style:const TextStyle(fontSize:11,color:Color(0xff626d80))),
      ])),
      Expanded(child: Stack(children: [
        FlutterMap(
          mapController: _mapController,
          options: MapOptions(
            initialCenter: active ?? const LatLng(0,0),
            initialZoom: active == null ? 2 : 13,
            minZoom: 2, maxZoom:19,
            onMapReady: () { _mapReady = true; if (hasLocation) _centerMap(LatLng(lat,lon)); },
            onTap: (_,point) => _pickPoint(point),
            onLongPress: (_,point) => _pickPoint(point),
          ),
          children: [
            TileLayer(urlTemplate:'https://tile.openstreetmap.org/{z}/{x}/{y}.png',
              userAgentPackageName:'com.weatherglass.weather_glass',maxNativeZoom:19),
            if (layer && radar != null) Opacity(opacity:0.64,child:TileLayer(
              urlTemplate:radar!,userAgentPackageName:'com.weatherglass.weather_glass',maxNativeZoom:7)),
            if (gps != null && _gpsAccuracy != null && _gpsAccuracy! > 0) CircleLayer(circles:[
              CircleMarker(point:gps,radius:_gpsAccuracy!,useRadiusInMeter:true,
                color:Colors.blue.withAlpha(35),borderColor:Colors.blue.withAlpha(150),borderStrokeWidth:1.5),
            ]),
            MarkerLayer(markers: [
              if (active != null) Marker(point:active,width:42,height:48,
                child:const Icon(Icons.location_on_rounded,color:Color(0xff24358b),size:40)),
              if (gps != null) Marker(point:gps,width:26,height:26,
                child:Tooltip(message:freshGps?'آخرین GPS ثبت‌شده':'موقعیت ذخیره‌شده GPS',
                  child:Container(decoration:BoxDecoration(shape:BoxShape.circle,
                    color:freshGps?Colors.blue:Colors.blueGrey,border:Border.all(color:Colors.white,width:3))))),
              if (pending != null) Marker(point:pending,width:44,height:48,
                child:const Icon(Icons.location_on_rounded,color:Color(0xffd97706),size:44)),
            ]),
          ],
        ),
        Positioned(top:8,right:8,child: Material(elevation:2,borderRadius:BorderRadius.circular(14),
          color:Colors.white,child:Padding(padding:const EdgeInsets.symmetric(horizontal:8),
            child:Row(mainAxisSize:MainAxisSize.min,children:[
              const Text('بارش',style:TextStyle(fontSize:12)),
              Switch(value:layer,onChanged:(value){setState(()=>layer=value);if(value) unawaited(_loadRadar());}),
            ])))),
        Positioned(top:8,left:8,child:Material(elevation:2,borderRadius:BorderRadius.circular(14),
          color:Colors.white,child:Column(mainAxisSize:MainAxisSize.min,children:[
            IconButton(tooltip:'GPS و انتخاب موقعیت فعلی',onPressed:locked?null:()=>_gps(),icon:const Icon(Icons.my_location,color:blue)),
            IconButton(tooltip:'بزرگ‌نمایی',onPressed:()=>_zoomMap(1),icon:const Icon(Icons.add)),
            IconButton(tooltip:'کوچک‌نمایی',onPressed:()=>_zoomMap(-1),icon:const Icon(Icons.remove)),
          ]))),
        Positioned(bottom:4,left:5,right:5,child:IgnorePointer(child:Container(
          padding:const EdgeInsets.all(4),color:Colors.white.withAlpha(225),
          child:Text('© OpenStreetMap contributors' + (layer ? ' | RainViewer' : ''),
            textAlign:TextAlign.center,style:const TextStyle(fontSize:9,color:Colors.black87))))),
      ])),
      Padding(padding:const EdgeInsets.fromLTRB(10,6,10,6),child:Column(
        crossAxisAlignment:CrossAxisAlignment.stretch,children:[
        Wrap(spacing:10,runSpacing:3,children:[
          const Text('● GPS',style:TextStyle(color:Colors.blue,fontSize:11)),
          const Text('● مکان پیش‌بینی',style:TextStyle(color:blue,fontSize:11)),
          if (pending != null) const Text('● نقطه پیشنهادی',style:TextStyle(color:Color(0xffd97706),fontSize:11)),
          if (gps != null && !freshGps) const Text('GPS ذخیره‌شده',style:TextStyle(fontSize:11)),
        ]),
        if (layer) Text(_radarLoading ? 'دریافت رادار بارش…' : radar == null ?
          'تصویر رادار در دسترس نیست؛ نقشه و پیش‌بینی نقطه همچنان فعال است.' :
          'آخرین تصویر رادار • تفکیک بارش محدود است و پوشش همه نقاط تضمین نیست.',
          style:const TextStyle(fontSize:10,color:Color(0xff626d80))),
        if (pending != null) Row(children:[
          Expanded(child:FilledButton.icon(onPressed:locked?null:_confirmMapPoint,
            icon:const Icon(Icons.check),label:Text(_confirming?'شناسایی نام مکان…':'تأیید و نمایش هواشناسی'))),
          const SizedBox(width:8),
          IconButton(tooltip:'لغو انتخاب',onPressed:locked?null:()=>setState(()=>_pendingPoint=null),icon:const Icon(Icons.close)),
        ]),
      ])),
    ]);
  }

  Widget airInfo() {
    final c = air?['current'] as Map<String, dynamic>?;
    final aqi = val(c, 'us_aqi')?.round();
    return ListView(children: [
      card(Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        const Text('شاخص کیفیت هوا (US AQI)',
            style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold)),
        Text(aqi == null ? 'ناموجود' : fa(aqi),
            style: const TextStyle(color: blue, fontSize: 50)),
        Text(aqi == null ? 'داده موجود نیست' :
             aqi <= 50 ? 'پاک' : aqi <= 100 ? 'قابل قبول' :
             aqi <= 150 ? 'ناسالم برای گروه‌های حساس' : aqi <= 200 ? 'ناسالم' : aqi <= 300 ? 'بسیار ناسالم' : 'خطرناک'),
      ])),
      card(Text('PM2.5: ' + number(val(c, 'pm2_5'), unit:' µg/m³',decimals:1))),
      card(Text('PM10: ' + number(val(c, 'pm10'), unit:' µg/m³',decimals:1))),
      card(const Text('داده‌ها از Open-Meteo Air Quality دریافت می‌شوند.')),
    ]);
  }

  Future<void> _refresh() async {
    if (busy || locating || _confirming) return;
    if (followGps) { await _gps(); }
    else { await _load(); }
  }

  Future<void> _openGlass() async {
    if (busy || locating) return;
    ref.invalidate(weatherControllerProvider);
    await Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => Theme(
      data: AppTheme.dark,
      child: Scaffold(
        backgroundColor: const Color(0xff183a60),
        appBar: AppBar(title: const Text('نمای شیشه‌ای')),
        body: const WeatherHomeScreen(),
      ),
    )));
  }

  Widget settings() => ListView(
    padding: const EdgeInsets.all(14),
    children: [
      section('ظاهر برنامه', 'نمای کامل، صفحه اصلی و پیش‌فرض برنامه است.'),
      card(Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        const ListTile(
          contentPadding: EdgeInsets.zero,
          leading: Icon(Icons.dashboard_outlined, color: blue),
          title: Text('نمای کامل هواشناسی'),
          subtitle: Text('نمای اصلی و پیش‌فرض'),
          trailing: Icon(Icons.check_circle, color: blue),
        ),
        const Divider(),
        OutlinedButton.icon(
          onPressed: busy || locating ? null : _openGlass,
          icon: const Icon(Icons.blur_on_rounded),
          label: const Text('نمای شیشه‌ای'),
        ),
        const Text('نمای قبلی همراه با پس‌زمینه و انیمیشن‌های آب‌وهوا'),
      ])),
      section('موقعیت مکانی', 'پیش‌بینی بر اساس مختصات موقعیت انتخاب‌شده'),
      card(Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Text(city, style: const TextStyle(fontWeight: FontWeight.bold)),
        if (areaDetail != null) Text(areaDetail!),
        if (hasLocation) Text('عرض: ' + fa(lat.toStringAsFixed(5)) + '  طول: ' + fa(lon.toStringAsFixed(5))),
        if (accuracy != null) Text('دقت تقریبی GPS: ' + number(accuracy, unit:' متر')),
        const SizedBox(height: 8),
        FilledButton.icon(onPressed: busy || locating || _confirming ? null : () => _gps(),
          icon: const Icon(Icons.my_location), label: const Text('شناسایی موقعیت فعلی')),
        OutlinedButton.icon(onPressed: busy || locating || _confirming ? null : _search,
          icon: const Icon(Icons.search), label: const Text('جستجوی شهر')),
        TextButton(onPressed: () async { await Geolocator.openLocationSettings(); }, child: const Text('تنظیمات GPS دستگاه')),
        TextButton(onPressed: () async { await Geolocator.openAppSettings(); }, child: const Text('مجوز موقعیت دقیق برنامه')),
      ])),
      section('درباره برنامه', 'WeatherGlass • Open-Meteo'),
      card(const Text('نام مکان از سرویس مکان‌یابی دستگاه دریافت می‌شود. در صورت ناموجود بودن، مختصات GPS نمایش داده می‌شود. دقت مدل هواشناسی با دقت GPS یکسان نیست.')),
    ],
  );

  @override
  Widget build(BuildContext context) => Theme(
    data: ThemeData(useMaterial3:true, fontFamily:'Vazirmatn', colorScheme:ColorScheme.fromSeed(seedColor:blue,brightness:Brightness.light),
      scaffoldBackgroundColor:const Color(0xfff4f6fa)),
    child: Directionality(
    textDirection: TextDirection.rtl,
    child: Scaffold(
      backgroundColor: const Color(0xfff4f6fa),
      appBar: AppBar(
        title: Text(tab == 1 ? 'رادار و نقشه' : hasLocation ? city : 'هواشناسی',maxLines:1,overflow:TextOverflow.ellipsis,style:const TextStyle(fontWeight:FontWeight.w700,fontSize:16)),
        actions: [
          IconButton(onPressed: busy || locating || _confirming ? null : _search, tooltip: 'انتخاب شهر',
              icon: const Icon(Icons.search)),
          IconButton(onPressed: busy || locating || _confirming ? null : () => _gps(), tooltip: 'موقعیت فعلی',
              icon: const Icon(Icons.my_location)),
          IconButton(onPressed: busy || locating || !hasLocation ? null : _refresh, tooltip:'به‌روزرسانی',
              icon: const Icon(Icons.refresh)),
        ],
      ),
      body: Column(children: [
        if (busy || locating || _confirming) const LinearProgressIndicator(),
        if (locationNote != null) Padding(padding:const EdgeInsets.all(8),child:Text(locationNote!,textAlign:TextAlign.center,style:const TextStyle(fontSize:12))),
        if (error != null) Padding(padding: const EdgeInsets.all(8),
            child: Text(error!, style: const TextStyle(color: Colors.red))),
        Expanded(child: IndexedStack(index: tab, children: [
          days(), radarMap(), airInfo(), settings(),
        ])),
      ]),
      bottomNavigationBar: NavigationBar(
        selectedIndex: tab,
        onDestinationSelected: (v) { setState(() => tab = v); if (v == 1) unawaited(_loadRadar()); },
        destinations: const [
          NavigationDestination(icon: Icon(Icons.wb_sunny_outlined), label: 'پیش‌بینی'),
          NavigationDestination(icon: Icon(Icons.radar), label: 'رادار و نقشه'),
          NavigationDestination(icon: Icon(Icons.air), label: 'کیفیت هوا'),
          NavigationDestination(icon: Icon(Icons.settings_outlined), label: 'تنظیمات'),
        ],
      ),
    ),
  ));
}
