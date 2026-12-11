import 'package:cozysafe/entries/csv_import.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('quoted fields keep commas, quotes and line breaks', () {
    final rows = parseCsv('a,"b, c","say ""hi""","two\nlines"\r\n\r\nx,y\n');
    expect(rows, [
      ['a', 'b, c', 'say "hi"', 'two\nlines'],
      ['x', 'y'],
    ]);
  });

  test('Chrome export', () {
    final r = readPasswordCsv('﻿name,url,username,password,note\n'
        'example.com,https://www.example.com/login,ann@example.com,s3cret!,hello\n')!;
    expect(r.logins.single.name, 'example.com');
    expect(r.logins.single.username, 'ann@example.com');
    expect(r.logins.single.password, 's3cret!');
    expect(r.logins.single.urls, ['https://www.example.com/login']);
    expect(r.logins.single.notes, 'hello');
  });

  test('Bitwarden export: logins only, the code kept', () {
    final r = readPasswordCsv('folder,favorite,type,name,notes,fields,reprompt,login_uri,login_username,login_password,login_totp\n'
        ',,login,Mail,,,,https://mail.example.com,ann,pw1,otpauth://totp/Mail:ann?secret=JBSWY3DPEHPK3PXP&issuer=Mail\n'
        ',,card,Visa,,,,,,,\n'
        ',,note,Wifi,the code,,,,,,\n')!;
    expect(r.logins, hasLength(1));
    expect(r.skipped, 2);
    expect(r.logins.single.totp, isNotNull);
  });

  test('1Password and Apple: Title, Url/URL, OTPAuth', () {
    final one = readPasswordCsv('Title,Url,Username,Password,OTPAuth,Favorite,Archived,Tags,Notes\n'
        'Bank,https://bank.example,me,pw,,false,false,,\n')!;
    expect(one.logins.single.name, 'Bank');
    final apple = readPasswordCsv('Title,URL,Username,Password,Notes,OTPAuth\n'
        ',https://shop.example.org/,me,pw,,\n')!;
    // No title: the site's name.
    expect(apple.logins.single.name, 'shop.example.org');
  });

  test('Proton Pass: username, else email', () {
    final r = readPasswordCsv('type,name,url,email,username,password,note,totp,createTime,modifyTime,vault\n'
        'login,A,https://a.example,a@mail.example,,pw,,,0,0,Personal\n'
        'login,B,https://b.example,b@mail.example,bee,pw,,,0,0,Personal\n')!;
    expect(r.logins[0].username, 'a@mail.example');
    expect(r.logins[1].username, 'bee');
  });

  test('a quote inside a field is a quote; an unclosed quoted field is not a file', () {
    expect(parseCsv('a,b"c,d\n'), [
      ['a', 'b"c', 'd'],
    ]);
    expect(parseCsv('name,password\n"Mail,pw\nBank,secret\n'), isNull);
    expect(readPasswordCsv('name,password\n"Mail,pw\nBank,secret\n'), isNull);
  });

  test('a code it cannot read stays in the notes', () {
    final r = readPasswordCsv('name,username,password,totp,notes\nMail,ann,pw,not-a-key!,hi\n')!;
    expect(r.logins.single.totp, isNull);
    expect(r.logins.single.notes, 'hi\n\nnot-a-key!');
  });

  test('not a password export', () {
    expect(readPasswordCsv('date,amount\n2026-01-01,4\n'), isNull);
    expect(readPasswordCsv(''), isNull);
  });

  test('site names', () {
    expect(siteName('https://www.Example.com:8443/a?b'), 'example.com');
    expect(siteName('example.org'), 'example.org');
  });
}
