{ Format 6's Vorbis packets (poavb6): every audio packet of the Vorbis
  streams in each file, coded by one model and decoded by a fresh one, the
  streams of a file one after another through the same model. A packet that
  Check refuses is left out, and must change nothing: the ones after it
  still come back. Some packets are also given to Check damaged before they
  are coded as they are. The last line ends in the BLAKE3 of all the
  streams: .github/test.sh compares it with the one of the build without
  vectors (test_vb6s, POA_SCALAR). }
program test_vb6;

{$I ../poa.inc}

uses SysUtils, Classes, poaogg, poacm, poavb6, poablake3;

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
  a, coded, all, dam: TBytes;
  sc: TOggScan;
  st: TOggStreams;
  pks: array of TPacketList;
  taken: array of array of Boolean;
  e, d: TVb6;
  ar: TArith;
  k, s, p, i, n: Integer;
  packets, raw, bad, streams, refused: Integer;
  inB, outB: Int64;
  q: PByte;
  h: THash16;
  hex: string;

function Audio(const pk: TBytes): Boolean;
begin
  Result := (Length(pk) > 0) and (pk[0] and 1 = 0);
end;

begin
  packets := 0; raw := 0; bad := 0; streams := 0; refused := 0; inB := 0; outB := 0;
  all := nil;
  for k := 1 to ParamCount do
  begin
    a := LoadFile(ParamStr(k));
    OggScan(a, sc);
    st := OggStreams(a, sc);
    pks := nil;
    taken := nil;
    SetLength(pks, Length(st));
    SetLength(taken, Length(st));
    e := TVb6.Create;
    ar.InitEncode;
    for s := 0 to High(st) do
    begin
      if st[s].Codec <> ocVorbis then Continue;
      pks[s] := OggStreamPackets(a, sc, st[s].Serial);
      if Length(pks[s]) < 3 then begin pks[s] := nil; Continue; end;
      e.SetHeaders(pks[s][0], pks[s][2]);
      if not e.Ready then begin Inc(refused); pks[s] := nil; Continue; end;
      Inc(streams);
      SetLength(taken[s], Length(pks[s]));
      for p := 3 to High(pks[s]) do
        if Audio(pks[s][p]) then
        begin
          if p mod 7 = 0 then
          begin
            dam := Copy(pks[s][p]);
            for i := 1 to 3 do
            begin
              n := (p * 31 + i * 977) mod Length(dam);
              dam[n] := dam[n] xor (1 shl ((p + i) and 7));
            end;
            e.Check(dam);
          end;
          taken[s][p] := e.Check(pks[s][p]);
          if taken[s][p] then
          begin
            e.Encode(ar, pks[s][p]);
            Inc(packets);
            Inc(inB, Length(pks[s][p]));
          end
          else Inc(raw);
        end;
    end;
    e.Free;
    coded := ar.Finish;
    Inc(outB, Length(coded));
    d := TVb6.Create;
    ar.InitDecode(coded, 0);
    try
      for s := 0 to High(st) do
      begin
        if pks[s] = nil then Continue;
        d.SetHeaders(pks[s][0], pks[s][2]);
        for p := 3 to High(pks[s]) do
          if taken[s][p] then
          begin
            n := d.Decode(ar, q);
            if (n <> Length(pks[s][p])) or (CompareByte(q^, pks[s][p][0], n) <> 0) then
              raise EPoaFormat.CreateFmt('stream %d, packet %d differs', [s, p]);
          end;
      end;
    except
      on x: EPoaFormat do
      begin
        Inc(bad);
        Writeln('  ', ExtractFileName(ParamStr(k)), ': ', x.Message);
      end;
    end;
    d.Free;
    n := Length(all);
    SetLength(all, n + Length(coded));
    if Length(coded) > 0 then Move(coded[0], all[n], Length(coded));
  end;
  h := Blake3_128(all);
  hex := '';
  for i := 0 to 15 do hex := hex + LowerCase(IntToHex(h[i], 2));
  Writeln('poavb6: ', streams, ' streams (', refused, ' refused), ', packets, ' packets (', raw, ' refused), ', inB, ' -> ', outB,
    ' bytes, ', bad, ' wrong; ', hex);
  if (bad > 0) or (packets = 0) then Halt(1);
end.
