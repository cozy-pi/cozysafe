// The stores' pictures (website_shots_test.dart with STORE=true): the app's real screen on a
// drawn device, under a short headline (owner 2026-12-16). Nothing on the screen is changed.
// The words must never name a price ("free") or another platform: Apple refuses both
// (guidelines 2.3.7 and 2.3.10).
import 'package:flutter/material.dart';

/// Screen → (headline, line under it) in English and Vietnamese.
const storeCaptions = <String, Map<String, (String, String)>>{
  'library': {
    'en': ('Keep your photos private', 'Encrypted on your device'),
    'vi': ('Ảnh riêng, cất trong két', 'Mã hoá ngay trên máy bạn'),
  },
  'blur': {
    'en': ('Blurred until you tap', 'So people beside you can\'t see'),
    'vi': ('Làm mờ, chạm mới rõ', 'Người bên cạnh không nhìn thấy'),
  },
  'home': {
    'en': ('One vault for everything', 'Photos, notes, files, passwords'),
    'vi': ('Mọi thứ trong một két', 'Ảnh, ghi chú, tệp, mật khẩu'),
  },
  'passwords': {
    'en': ('Passwords and 2FA codes', 'Tap a code to copy it'),
    'vi': ('Mật khẩu và mã xác minh', 'Chạm vào mã để sao chép'),
  },
  'lock': {
    'en': ('Only you can open it', 'No account. Not even we can.'),
    'vi': ('Chỉ bạn mở được', 'Chúng tôi cũng không mở được'),
  },
  'notes': {
    'en': ('Notes nobody else reads', 'The list shows titles only'),
    'vi': ('Ghi chú chỉ mình bạn đọc', 'Danh sách chỉ hiện tiêu đề'),
  },
  'files': {
    'en': ('Documents, safe at hand', 'Open PDFs inside the app'),
    'vi': ('Giấy tờ luôn bên mình', 'Mở PDF ngay trong ứng dụng'),
  },
  'sync': {
    'en': ('Sync between devices', 'Encrypted before it leaves'),
    'vi': ('Đồng bộ giữa các máy', 'Mã hoá trước khi rời máy'),
  },
  'photo': {
    'en': ('Clear when you want it', 'Full screen, swipe to the next'),
    'vi': ('Xem rõ khi bạn muốn', 'Toàn màn hình, vuốt sang ảnh kế'),
  },
  'voice': {
    'en': ('Private voice memos', 'Encrypted when you stop recording'),
    'vi': ('Ghi âm riêng tư', 'Mã hoá ngay khi dừng ghi'),
  },
  'settings': {
    'en': ('You set the rules', 'Auto-lock, Recovery Key, backup'),
    'vi': ('Bạn đặt luật', 'Tự khoá, Khoá khôi phục, sao lưu'),
  },
};

/// On a computer: a click, not a tap.
const _computerCaptions = <String, Map<String, (String, String)>>{
  'blur': {
    'en': ('Blurred until you click', 'So people beside you can\'t see'),
    'vi': ('Làm mờ, nhấp mới rõ', 'Người bên cạnh không nhìn thấy'),
  },
  'passwords': {
    'en': ('Passwords and 2FA codes', 'Click a code to copy it'),
    'vi': ('Mật khẩu và mã xác minh', 'Nhấp vào mã để sao chép'),
  },
  'photo': {
    'en': ('Clear when you want it', 'Photos open inside the app'),
    'vi': ('Xem rõ khi bạn muốn', 'Ảnh mở ngay trong ứng dụng'),
  },
};

class StoreFrame extends StatelessWidget {
  const StoreFrame({super.key, required this.device, required this.screen, required this.lang,
    required this.size, required this.top, required this.image});

  final String device, screen, lang;
  final Size size;

  /// The status bar's height on the bare screen.
  final double top;
  final ImageProvider image;

  @override
  Widget build(BuildContext context) {
    final computer = device == 'mac' || device == 'windows';
    final (title, line) = (computer || device == 'ipad' && screen == 'photo' ? _computerCaptions[screen] : null)?[lang] ?? storeCaptions[screen]![lang]!;
    final phone = device == 'iphone' || device == 'play';
    final w = size.width, h = size.height;
    // The headline's band, then the whole device: its bottom bar is part of the picture.
    final band = h * (phone ? .175 : computer ? .19 : .17);
    final bezel = w * (computer ? .004 : phone ? .022 : .016);
    final room = h - band - h * .035 - bezel * 2;
    final k = room / h;
    final radius = computer ? 10.0 : w * k * (phone ? .12 : .04);
    final titleSize = phone ? w * .082 : computer ? h * .062 : h * .047;
    final bar = screen == 'photo' && w < 700 ? Colors.white : const Color(0xFF16191B);
    Text words(String s, TextStyle style) => Text(s, textAlign: TextAlign.center, maxLines: 1, softWrap: false, style: style);
    return Directionality(
      textDirection: TextDirection.ltr,
      child: DecoratedBox(
        decoration: const BoxDecoration(
          gradient: LinearGradient(begin: Alignment.topCenter, end: Alignment.bottomCenter,
              colors: [Color(0xFF1D705E), Color(0xFF0F4337)]),
        ),
        child: Column(children: [
          SizedBox(
            height: band,
            width: w,
            child: Padding(
              padding: EdgeInsets.symmetric(horizontal: w * .06),
              child: FittedBox(
                fit: BoxFit.scaleDown,
                child: Column(mainAxisSize: MainAxisSize.min, children: [
                  words(title, TextStyle(fontFamily: 'Roboto', fontSize: titleSize, height: 1.15, fontWeight: FontWeight.w800, color: Colors.white)),
                  SizedBox(height: titleSize * .22),
                  words(line, TextStyle(fontFamily: 'Roboto', fontSize: titleSize * .56, height: 1.25, fontWeight: FontWeight.w500, color: const Color(0xFFF3D08E))),
                ]),
              ),
            ),
          ),
          Container(
            padding: EdgeInsets.all(bezel),
            decoration: BoxDecoration(
              color: const Color(0xFF0B0E0D),
              borderRadius: BorderRadius.circular(radius + bezel),
              boxShadow: const [BoxShadow(color: Color(0x66000000), blurRadius: 30, offset: Offset(0, 12))],
            ),
            child: ClipRRect(
              borderRadius: BorderRadius.circular(radius),
              child: SizedBox(
                width: w * k,
                height: room,
                child: FittedBox(
                  child: SizedBox(
                    width: w,
                    height: h,
                    child: Stack(children: [
                      Positioned.fill(child: Image(image: image, fit: BoxFit.fill, filterQuality: FilterQuality.high)),
                      if (!computer) Positioned(left: 0, right: 0, top: 0, height: top, child: _StatusBar(device: device, color: bar)),
                    ]),
                  ),
                ),
              ),
            ),
          ),
        ]),
      ),
    );
  }
}

/// The time, the battery and the camera's cut-out: the bare screen leaves their place empty.
class _StatusBar extends StatelessWidget {
  const _StatusBar({required this.device, required this.color});
  final String device;
  final Color color;

  @override
  Widget build(BuildContext context) {
    final island = device == 'iphone';
    final size = island ? 17.0 : 13.0;
    return Stack(alignment: Alignment.center, children: [
      if (island)
        Container(width: 122, height: 36, decoration: BoxDecoration(color: Colors.black, borderRadius: BorderRadius.circular(18)))
      else if (device == 'play')
        Container(width: 12, height: 12, decoration: const BoxDecoration(color: Colors.black, shape: BoxShape.circle)),
      Padding(
        padding: EdgeInsets.symmetric(horizontal: island ? 44 : 20),
        child: Row(mainAxisAlignment: MainAxisAlignment.spaceBetween, children: [
          Text('9:41', style: TextStyle(fontFamily: 'Roboto', fontSize: size, fontWeight: FontWeight.w600, color: color)),
          Row(children: [
            Icon(Icons.wifi_rounded, size: size + 2, color: color),
            const SizedBox(width: 4),
            RotatedBox(quarterTurns: 1, child: Icon(Icons.battery_full_rounded, size: size + 4, color: color)),
          ]),
        ]),
      ),
    ]);
  }
}
