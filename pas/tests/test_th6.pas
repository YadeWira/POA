{ Format 6's Theora frames (poath6): every frame of the Theora streams in
  each file, coded by one model and decoded by a fresh one, with the
  smallest and the largest tables. A frame that Check refuses is left out,
  and must change nothing: the ones after it still come back. The last
  line ends in the BLAKE3 of all the streams: .github/test.sh compares it
  with the one of the build without vectors (test_th6s, POA_SCALAR). }
program test_th6;

{$I ../poa.inc}

uses SysUtils, Classes, poaogg, poacm, poath6, poablake3;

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
  a, coded, all: TBytes;
  sc: TOggScan;
  st: TOggStreams;
  pks: TPacketList;
  taken: array of Boolean;
  e, d: TTh6;
  ar: TArith;
  k, s, p, i, bits, used, n: Integer;
  frames, raw, bad, streams: Integer;
  inB, outB: Int64;
  h: THash16;
  hex: string;
  same: Boolean;
begin
  frames := 0; raw := 0; bad := 0; streams := 0; inB := 0; outB := 0;
  all := nil;
  for k := 1 to ParamCount do
  begin
    a := LoadFile(ParamStr(k));
    OggScan(a, sc);
    st := OggStreams(a, sc);
    for s := 0 to High(st) do
    begin
      if st[s].Codec <> ocTheora then Continue;
      pks := OggStreamPackets(a, sc, st[s].Serial);
      if Length(pks) < 3 then Continue;
      for i := 0 to 1 do
      begin
        bits := 12 + 4 * i;
        e := TTh6.Create(pks[0], pks[2], bits);
        d := TTh6.Create(pks[0], pks[2], bits);
        if not e.Ready then begin e.Free; d.Free; Break; end;
        Inc(streams);
        taken := nil;
        SetLength(taken, Length(pks));
        ar.InitEncode;
        for p := 3 to High(pks) do
          if (Length(pks[p]) > 0) and (pks[p][0] and $80 = 0) then
          begin
            taken[p] := e.Check(pks[p]);
            if taken[p] then
            begin
              e.Encode(ar);
              Inc(frames);
              Inc(inB, Length(pks[p]));
            end
            else Inc(raw);
          end;
        coded := ar.Finish;
        Inc(outB, Length(coded));
        ar.InitDecode(coded, 0);
        for p := 3 to High(pks) do
          if taken[p] then
          begin
            used := d.Decode(ar, Length(pks[p]));
            same := used >= 0;
            for n := 0 to used - 1 do
              if n < Length(pks[p]) then same := same and (d.Out[n] = pks[p][n])
              else same := same and (d.Out[n] = 0);
            if not same then
            begin
              Inc(bad);
              Writeln('  ', ExtractFileName(ParamStr(k)), ': packet ', p, ' differs (tables of 2^', bits, ')');
              Break;
            end;
          end;
        n := Length(all);
        SetLength(all, n + Length(coded));
        if Length(coded) > 0 then Move(coded[0], all[n], Length(coded));
        e.Free;
        d.Free;
      end;
    end;
  end;
  h := Blake3_128(all);
  hex := '';
  for i := 0 to 15 do hex := hex + LowerCase(IntToHex(h[i], 2));
  Writeln('poath6: ', streams, ' streams, ', frames, ' frames (', raw, ' refused), ', inB, ' -> ', outB, ' bytes, ',
    bad, ' wrong; ', hex);
  if (bad > 0) or (frames = 0) then Halt(1);
end.
