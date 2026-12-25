{ Format 6's FLAC frames (poafl6): every frame of each native FLAC file
  that its reader takes, coded by one model and decoded by a fresh one. Then
  what was coded is decoded again with a bit turned, a few times: whatever
  comes out, it ends, with an error or with other frames. The last line ends
  in the BLAKE3 of all the streams: .github/test.sh compares it with the one
  of the build without vectors (test_fl6s, POA_SCALAR). }
program test_fl6;

{$I ../poa.inc}

uses SysUtils, Classes, poaogg, poacm, poaflac, poaflnat, poafl6, poablake3;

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
  nch, bps: Integer;
  ar: TArith;
  frames, raw, bad, turned, failed, k, i, n, t: Integer;
  inB, outB: Int64;
  h: THash16;
  hex: string;

{ the packets of a file: from its Ogg stream, or cut as poaformat does }
procedure Packets;
var
  sc: TOggScan;
  st: TOggStreams;
  l: TPacketList;
  cuts: TFlnCuts;
  metaEnd, frs, p: SizeInt;
  j, s: Integer;
  inf: TFlInfo;
begin
  pks := nil;
  nch := 0;
  OggScan(a, sc);
  if Length(sc.Pages) > 0 then
  begin
    st := OggStreams(a, sc);
    for s := 0 to High(st) do
      if st[s].Codec = ocFlac then
      begin
        l := OggStreamPackets(a, sc, st[s].Serial);
        SetLength(pks, Length(l));
        for j := 0 to High(l) do pks[j] := l[j];
        Break;
      end;
  end
  else
  begin
    cuts := FlacNativeSplit(a, metaEnd, frs);
    SetLength(pks, Length(cuts));
    p := 0;
    for j := 0 to High(cuts) do begin pks[j] := Copy(a, p, cuts[j] - p); p := cuts[j]; end;
  end;
  if Length(pks) = 0 then Exit;
  { an Ogg stream's first packet, or the STREAMINFO of a native file }
  if not FlacReadInfo(@pks[0][0], Length(pks[0]), inf) then
  begin
    p := 0;
    while (p + 42 <= Length(pks[0])) and (CompareByte(pks[0][p], PChar('fLaC')^, 4) <> 0) do Inc(p);
    if (p + 42 > Length(pks[0])) or not FlacStreamInfo(@pks[0][p + 8], inf) then begin pks := nil; Exit; end;
  end;
  nch := inf.Channels;
  bps := inf.Bps;
end;

{ the frames through a new model; decoding, how many differ }
function Run(enc: Boolean): Integer;
var
  m: TFl6;
  j: Integer;
  used: SizeInt;
  pk: TBytes;
begin
  Result := 0;
  m := TFl6.Create(nch, bps);
  try
    for j := 1 to High(pks) do
    begin
      if Length(pks[j]) = 0 then Continue;
      if enc then
      begin
        used := m.Read(@pks[j][0], Length(pks[j]));
        if used <> Length(pks[j]) then begin Inc(raw); pks[j] := nil; Continue; end;
        m.Still;
        m.Encode(ar);
        Inc(frames);
        Inc(inB, used);
      end
      else
      begin
        pk := nil;
        m.Decode(ar, pk, 1 shl 24);
        if (Length(pk) <> Length(pks[j])) or (CompareByte(pk[0], pks[j][0], Length(pk)) <> 0) then Inc(Result);
      end;
    end;
  finally
    m.Free;
  end;
end;

begin
  frames := 0; raw := 0; bad := 0; turned := 0; failed := 0; inB := 0; outB := 0;
  all := nil;
  for k := 1 to ParamCount do
  begin
    a := LoadFile(ParamStr(k));
    Packets;
    if (Length(pks) = 0) or (bps > 24) then Continue;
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
    if n > 0 then Writeln('  ', ExtractFileName(ParamStr(k)), ': ', n, ' frames differ');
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
  Writeln('poafl6: ', frames, ' frames (', raw, ' refused), ', inB, ' -> ', outB, ' bytes, ', bad, ' wrong; ', turned,
    ' damaged, ', failed, ' ended in an error; ', hex);
  if (bad > 0) or (frames = 0) then Halt(1);
end.
