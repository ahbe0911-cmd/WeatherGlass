import 'dart:convert';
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

  @override
  void initState() { super.initState(); WidgetsBinding.instance.addObserver(this); _restore(); }

  @override
  void dispose() { WidgetsBinding.instance.removeObserver(this); super.dispose(); }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed && followGps && !busy && !locating &&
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
    else if (mounted) setState(() => locationNote = 'برای شروع، موقعیت فعلی یا شهر دلخواه را انتخاب کنید.');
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
      try {
        final a = await _get(Uri.https('air-quality-api.open-meteo.com', '/v1/air-quality', {
          'latitude': requestLat.toString(), 'longitude': requestLon.toString(),
          'timezone': 'auto', 'current': 'us_aqi,pm2_5,pm10',
        }));
        if (mounted && request == generation) setState(() => air = a);
      } catch (_) {}
      try {
        final r = await _get(Uri.https('api.rainviewer.com', '/public/weather-maps.json'));
        final past = (r['radar'] as Map<String, dynamic>?)?['past'] as List<dynamic>?;
        if (past != null && past.isNotEmpty) {
          final f = past.last as Map<String, dynamic>;
          if (mounted && request == generation) setState(() => radar =
              r['host'].toString() + f['path'].toString() + '/256/{z}/{x}/{y}/2/1_1.png');
        }
      } catch (_) {}
    } catch (e) {
      if (mounted && request == generation) setState(() { error = 'به‌روزرسانی انجام نشد؛ اتصال اینترنت را بررسی کنید.'; cached = weather != null; });
    } finally {
      if (mounted && request == generation) setState(() => busy = false);
    }
  }

  Future<void> _select(double a, double b, String name, {required bool gps, double? meters, String? detail}) async {
    if (!mounted) return;
    ++generation;
    final changed = !hasLocation || lat != a || lon != b;
    setState(() {
      lat = a; lon = b; city = name; hasLocation = true; accuracy = meters;
      followGps = gps; locationFresh = gps; areaDetail = detail;
      if (changed) { weather = null; air = null; radar = null; updated = null; cached = false; }
      error = null;
    });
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
    await p.setDouble('saved_latitude', a);
    await p.setDouble('saved_longitude', b);
    if (detail != null) { await p.setString('meteored_area_detail', detail); }
    else { await p.remove('meteored_area_detail'); }
    if (meters != null) { await p.setDouble('meteored_accuracy', meters); }
    else { await p.remove('meteored_accuracy'); }
    await _load();
  }

  Future<void> _gps({bool requestPermission = true}) async {
    if (locating || busy) return;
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
    if (busy || locating) return;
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
            Text(followGps ? (locationFresh ? 'مختصات فعلی دستگاه' : 'آخرین موقعیت ذخیره‌شده') : 'شهر انتخاب‌شده',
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
        const Text('موقعیت فعلی یا شهر موردنظر را انتخاب کنید.',textAlign:TextAlign.center),
        const SizedBox(height:16),
        FilledButton.icon(onPressed: locating ? null : () => _gps(), icon: const Icon(Icons.my_location), label: const Text('موقعیت فعلی')),
        TextButton.icon(onPressed: locating ? null : _search, icon: const Icon(Icons.search), label: const Text('جستجوی شهر')),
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

  Widget radarMap() => !hasLocation ? const Center(child: Text('ابتدا موقعیت را انتخاب کنید.')) : Stack(children: [
    FlutterMap(
      key: ValueKey(lat.toString() + ':' + lon.toString()),
      options: MapOptions(initialCenter: LatLng(lat, lon), initialZoom: 6),
      children: [
        TileLayer(urlTemplate: 'https://tile.openstreetmap.org/{z}/{x}/{y}.png',
          userAgentPackageName: 'com.weatherglass.weather_glass'),
        if (layer && radar != null) TileLayer(urlTemplate: radar!,
          userAgentPackageName: 'com.weatherglass.weather_glass'),
        MarkerLayer(markers: [Marker(
          point: LatLng(lat, lon), width: 40, height: 40,
          child: const Icon(Icons.place, color: blue, size: 38))]),
      ],
    ),
    Positioned(top: 10, right: 10, left: 10, child: card(Row(children: [
      const Expanded(child: Text('لایه رادار بارش')),
      Switch(value: layer, onChanged: (v) => setState(() => layer = v)),
    ]))),
    Positioned(bottom: 12, right: 8, left: 8,
      child: card(Text(radar == null ? 'رادار در دسترس نیست' :
        '© OpenStreetMap contributors | RainViewer',
        textAlign: TextAlign.center, style: const TextStyle(fontSize: 11)))),
  ]);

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
    if (busy || locating) return;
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
        FilledButton.icon(onPressed: busy || locating ? null : () => _gps(),
          icon: const Icon(Icons.my_location), label: const Text('شناسایی موقعیت فعلی')),
        OutlinedButton.icon(onPressed: busy || locating ? null : _search,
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
        title: const Text('هواشناسی',style:TextStyle(fontWeight:FontWeight.w700)),
        actions: [
          IconButton(onPressed: busy || locating ? null : _search, tooltip: 'انتخاب شهر',
              icon: const Icon(Icons.search)),
          IconButton(onPressed: busy || locating ? null : () => _gps(), tooltip: 'موقعیت فعلی',
              icon: const Icon(Icons.my_location)),
          IconButton(onPressed: busy || locating || !hasLocation ? null : _refresh, tooltip:'به‌روزرسانی',
              icon: const Icon(Icons.refresh)),
        ],
      ),
      body: Column(children: [
        if (busy || locating) const LinearProgressIndicator(),
        if (locationNote != null) Padding(padding:const EdgeInsets.all(8),child:Text(locationNote!,textAlign:TextAlign.center,style:const TextStyle(fontSize:12))),
        if (error != null) Padding(padding: const EdgeInsets.all(8),
            child: Text(error!, style: const TextStyle(color: Colors.red))),
        Expanded(child: IndexedStack(index: tab, children: [
          days(), radarMap(), airInfo(), settings(),
        ])),
      ]),
      bottomNavigationBar: NavigationBar(
        selectedIndex: tab,
        onDestinationSelected: (v) => setState(() => tab = v),
        destinations: const [
          NavigationDestination(icon: Icon(Icons.wb_sunny_outlined), label: 'پیش‌بینی'),
          NavigationDestination(icon: Icon(Icons.radar), label: 'رادار'),
          NavigationDestination(icon: Icon(Icons.air), label: 'کیفیت هوا'),
          NavigationDestination(icon: Icon(Icons.settings_outlined), label: 'تنظیمات'),
        ],
      ),
    ),
  ));
}
