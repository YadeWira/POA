{ Format 6's Speex packets (poasx6): every packet of the Speex streams in
  each file that the reader takes, coded by one model and decoded by a fresh
  one; the packets again with bits turned, which it may refuse. Then what was
  coded is decoded with a bit turned, a few times: whatever comes out, it
  ends, with an error or with other packets. The last line ends in the
  BLAKE3 of all the streams: .github/test.sh compares it with the one of the
  build without vectors (test_sx6s, POA_SCALAR). }
program test_sx6;

{$I ../poa.inc}

uses SysUtils, Classes, poaogg, poacm, poaspeex, poasx6, poablake3;

function LoadFile(const fn: string): TBytes;
var
  f: TFileStream;
begin
  Result := nil;
  f := TFileStream.Create(fn, fmOpenRead or fmShareDenyNone);
  try
    SetLength(Result, f.Size);
    if Length(Result) > 0 then f.ReadBuffer(Result[0], Length(Result));
  finally
    f.Free;
  end;
end;

var
  a, coded, dam, all: TBytes;
  pks: array of TBytes;
  ar: TArith;
  setup: TSxSetup;
  coded1, refused, bad, turned, failed, k, i, n, t: Integer;
  inB, outB: Int64;
  seed: LongWord;
  h: THash16;
  hex: string;

function Rnd(m: LongWord): LongWord;
begin
  seed := LongWord(QWord(seed) * 1664525 + 1013904223);
  Result := (seed shr 8) mod m;
end;

{ the packets of the file's Speex stream, then the same with bits turned }
procedure Packets;
var
  sc: TOggScan;
  st: TOggStreams;
  l: TPacketList;
  j, s, first, m: Integer;
begin
  pks := nil;
  OggScan(a, sc);
  st := OggStreams(a, sc);
  for s := 0 to High(st) do
    if st[s].Codec = ocSpeex then
    begin
      l := OggStreamPackets(a, sc, st[s].Serial);
      if (Length(l) = 0) or (Length(l[0]) = 0) or not SpeexReadHeader(@l[0][0], Length(l[0]), setup) then Continue;
      first := 2 + setup.Extra;
      m := Length(l) - first;
      if m <= 0 then Continue;
      SetLength(pks, 2 * m);
      for j := 0 to m - 1 do
      begin
        pks[j] := Copy(l[first + j]);
        pks[m + j] := Copy(l[first + j]);
        if Length(pks[m + j]) > 0 then
          pks[m + j][Rnd(Length(pks[m + j]))] := Rnd(256);
      end;
      Exit;
    end;
end;

{ the packets through a new model; decoding, how many differ }
function Run(enc: Boolean): Integer;
var
  m: TSx6;
  j: Integer;
  used: LongInt;
  pk: TBytes;
begin
  Result := 0;
  m := TSx6.Create(16);
  try
    m.Stream(setup.Mode, setup.Fpp);
    for j := 0 to High(pks) do
    begin
      if Length(pks[j]) = 0 then Continue;
      if enc then
      begin
        if not m.Read(pks[j]) then begin Inc(refused); pks[j] := nil; Continue; end;
        used := m.Encode(ar, Length(pks[j]));
        Inc(coded1);
        Inc(inB, used);
        SetLength(pks[j], used);
      end
      else
      begin
        pk := nil;
        SetLength(pk, Length(pks[j]));
        used := m.Decode(ar, pk);
        if (used <> Length(pk)) or (CompareByte(pk[0], pks[j][0], used) <> 0) then Inc(Result);
      end;
    end;
  finally
    m.Free;
  end;
end;

begin
  coded1 := 0; refused := 0; bad := 0; turned := 0; failed := 0; inB := 0; outB := 0;
  all := nil;
  seed := 7;
  for k := 1 to ParamCount do
  begin
    a := LoadFile(ParamStr(k));
    Packets;
    if Length(pks) = 0 then Continue;
    ar.InitEncode;
    Run(True);
    coded := ar.Finish;
    Inc(outB, Length(coded));
    ar.InitDecode(coded, 0);
    try
      n := Run(False);
    except
      on x: EPoaFormat do begin n := 1; Writeln('  ', ExtractFileName(ParamStr(k)), ': ', x.Message); end;
    end;
    if n > 0 then Writeln('  ', ExtractFileName(ParamStr(k)), ': ', n, ' packets differ');
    Inc(bad, n);
    for t := 1 to 6 do
    begin
      dam := Copy(coded);
      i := Length(dam) * t div 9;
      dam[i] := dam[i] xor (1 shl (t and 7));
      ar.InitDecode(dam, 0);
      Inc(turned);
      try
        Run(False);
      except
        on EPoaFormat do Inc(failed);
      end;
    end;
    n := Length(all);
    SetLength(all, n + Length(coded));
    if Length(coded) > 0 then Move(coded[0], all[n], Length(coded));
  end;
  h := Blake3_128(all);
  hex := '';
  for i := 0 to 15 do hex := hex + LowerCase(IntToHex(h[i], 2));
  Writeln('poasx6: ', coded1, ' packets (', refused, ' refused), ', inB, ' -> ', outB, ' bytes, ', bad, ' wrong; ', turned,
    ' damaged, ', failed, ' ended in an error; ', hex);
  if (bad > 0) or (coded1 = 0) then Halt(1);
end.
