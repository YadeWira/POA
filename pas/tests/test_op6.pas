{ Format 6's Opus frames (poaop6): every CELT, SILK and hybrid frame of the
  Opus streams in each file that the readers write back exact, coded by one
  model and decoded by a fresh one. Then what was coded is decoded again
  with a bit turned, a few times: whatever comes out, it ends, with an
  error or with other frames. The last line ends in the BLAKE3 of all the
  streams: .github/test.sh compares it with the one of the build without
  vectors (test_op6s, POA_SCALAR). }
program test_op6;

{$I ../poa.inc}

uses SysUtils, Classes, poaogg, poacm, poaopus, poasilk, poaop6, poablake3;

type
  TFrameRef = record
    P, Off, Len: Integer;
    Toc: Byte;
  end;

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
  pks: TPacketList;
  fr: TOpFrames;
  refs: array of TFrameRef;
  nref, k, s, p, f, i, n, t, frames, silk, raw, bad, turned, failed: Integer;
  ar: TArith;
  chk: TOpCoder;
  inB, outB: Int64;
  h: THash16;
  hex: string;

{ the frames through a new model; decoding, how many differ }
function Run(enc: Boolean): Integer;
var
  c: TOpCoder;
  m: TOp6Model;
  j, red: Integer;
begin
  Result := 0;
  c := TOpCoder.Create;
  m := TOp6Model.Create;
  try
    m.Ac := @ar;
    c.Hook := m;
    c.Ox := m.M;
    for j := 0 to nref - 1 do
      with refs[j] do
      begin
        red := 0;
        if enc then c.InitDecode(pks[P][Off], Len)
        else if OpusIsSilk(Toc) then c.InitEncode(SilkEncodeRoom(Toc, Len))
        else c.InitEncode(Len);
        m.StartFrame(c);
        if OpusIsSilk(Toc) then SilkFrame(c, Toc, Len, red)
        else
        begin
          CeltSetup(c, Toc);
          CeltFrame(c);
        end;
        if enc then Continue;
        c.Done;
        if c.Err or not CompareMem(@c.Buf[0], @pks[P][Off], Len - red) then Inc(Result);
      end;
  finally
    m.Free;
    c.Free;
  end;
end;

begin
  frames := 0; silk := 0; raw := 0; bad := 0; turned := 0; failed := 0; inB := 0; outB := 0;
  all := nil;
  chk := TOpCoder.Create;
  for k := 1 to ParamCount do
  begin
    a := LoadFile(ParamStr(k));
    OggScan(a, sc);
    st := OggStreams(a, sc);
    for s := 0 to High(st) do
    begin
      if st[s].Codec <> ocOpus then Continue;
      pks := OggStreamPackets(a, sc, st[s].Serial);
      nref := 0;
      refs := nil;
      for p := 2 to High(pks) do
        if (Length(pks[p]) > 0) and OpusFrames(pks[p], Length(pks[p]), fr) then
          for f := 0 to fr.Count - 1 do
          begin
            if fr.Lens[f] <= 1 then Continue;
            if OpusIsSilk(fr.Toc) then
            begin
              if not SilkRoundTrip(pks[p][fr.Offs[f]], fr.Lens[f], fr.Toc, chk) then begin Inc(raw); Continue; end;
              Inc(silk);
            end
            else if not CeltRoundTrip(pks[p][fr.Offs[f]], fr.Lens[f], fr.Toc, chk) then begin Inc(raw); Continue; end;
            if nref >= Length(refs) then SetLength(refs, 2 * nref + 64);
            refs[nref].P := p; refs[nref].Off := fr.Offs[f]; refs[nref].Len := fr.Lens[f];
            refs[nref].Toc := fr.Toc;
            Inc(nref);
            Inc(inB, fr.Lens[f]);
          end;
      if nref = 0 then Continue;
      Inc(frames, nref);
      ar.InitEncode;
      Run(True);
      coded := ar.Finish;
      Inc(outB, Length(coded));
      ar.InitDecode(coded, 0);
      try
        n := Run(False);
      except
        on x: Exception do begin n := 1; Writeln('  ', ExtractFileName(ParamStr(k)), ': ', x.Message); end;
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
          on EOpus do Inc(failed);
          on EPoaFormat do Inc(failed);
        end;
      end;
      n := Length(all);
      SetLength(all, n + Length(coded));
      if Length(coded) > 0 then Move(coded[0], all[n], Length(coded));
    end;
  end;
  h := Blake3_128(all);
  hex := '';
  for i := 0 to 15 do hex := hex + LowerCase(IntToHex(h[i], 2));
  Writeln('poaop6: ', frames, ' frames (', silk, ' SILK or hybrid; ', raw, ' refused), ', inB, ' -> ', outB, ' bytes, ',
    bad, ' wrong; ', turned, ' damaged, ', failed, ' ended in an error; ', hex);
  if (bad > 0) or (frames = 0) then Halt(1);
end.
