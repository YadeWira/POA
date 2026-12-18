{ Codes the CELT frames of the Opus streams in each file with the model,
  then decodes them with a fresh model, writes each frame back with the
  range encoder and checks it is the original. Prints the frame bytes and
  the coded size. }
program test_opmodel;

{$I ../poa.inc}

uses SysUtils, Classes, TypInfo, poaogg, poacm, poaopus, poaopmodel;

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

procedure Setup(c: TOpCoder; toc: Byte);
begin
  c.LM := OpusCeltLM(toc);
  if OpusStereo(toc) then c.Chans := 2 else c.Chans := 1;
  c.StartBand := 0;
  c.EndBand := OpusCeltEnd(toc);
end;

var
  a, coded: TBytes;
  sc: TOggScan;
  st: TOggStreams;
  pks: TPacketList;
  fr: TOpFrames;
  refs: array of TFrameRef;
  nref, k, s, p, f, bad: Integer;
  c: TOpCoder;
  m: TOpModel;
  ar: TArith;
  inB, outB, totIn, totOut: Int64;
  totBadAll: Integer;
  t0: QWord;
  tabBits: Integer;
  el: TOpElem;
  totCost: array[TOpElem] of Double;
begin
  FillChar(totCost, SizeOf(totCost), 0);
  tabBits := 20;
  if GetEnvironmentVariable('OPBITS') <> '' then tabBits := StrToInt(GetEnvironmentVariable('OPBITS'));
  totIn := 0; totOut := 0; totBadAll := 0;
  c := TOpCoder.Create;
  for k := 1 to ParamCount do
  begin
    a := LoadFile(ParamStr(k));
    OggScan(a, sc);
    st := OggStreams(a, sc);
    nref := 0; refs := nil; pks := nil;
    for s := 0 to High(st) do
      if st[s].Codec = ocOpus then
      begin
        pks := OggStreamPackets(a, sc, st[s].Serial);
        Break;
      end;
    for p := 2 to High(pks) do
      if (Length(pks[p]) > 0) and OpusFrames(pks[p], Length(pks[p]), fr) and OpusIsCelt(fr.Toc) then
        for f := 0 to fr.Count - 1 do
          if fr.Lens[f] > 1 then
          begin
            if nref >= Length(refs) then SetLength(refs, 2 * nref + 64);
            refs[nref].P := p; refs[nref].Off := fr.Offs[f]; refs[nref].Len := fr.Lens[f];
            refs[nref].Toc := fr.Toc;
            Inc(nref);
          end;
    if nref = 0 then Continue;
    t0 := GetTickCount64;
    m := TOpModel.Create(tabBits);
    m.Stat := True;
    ar.InitEncode;
    m.Ac := @ar;
    inB := 0;
    for f := 0 to nref - 1 do
    begin
      c.Hook := m;
      c.InitDecode(pks[refs[f].P][refs[f].Off], refs[f].Len);
      Setup(c, refs[f].Toc);
      m.StartFrame(c);
      CeltFrame(c);
      Inc(inB, refs[f].Len);
    end;
    coded := ar.Finish;
    for el := Low(TOpElem) to High(TOpElem) do
      totCost[el] := totCost[el] + m.Cost[el];
    m.Free;
    outB := Length(coded);
    bad := 0;
    if GetEnvironmentVariable('NODEC') = '' then
    begin
      m := TOpModel.Create(tabBits);
      ar.InitDecode(coded, 0);
      m.Ac := @ar;
      for f := 0 to nref - 1 do
      begin
        c.Hook := m;
        c.InitEncode(refs[f].Len);
        Setup(c, refs[f].Toc);
        m.StartFrame(c);
        CeltFrame(c);
        c.Done;
        if c.Err or not CompareMem(@c.Buf[0], @pks[refs[f].P][refs[f].Off], refs[f].Len) then Inc(bad);
      end;
      m.Free;
    end;
    Writeln(Format('%-58s %9d -> %9d  %6.2f%%  bad %d  %.1fs',
      [ExtractFileName(ParamStr(k)), inB, outB, 100.0 * outB / inB, bad, (GetTickCount64 - t0) / 1000]));
    Inc(totIn, inB); Inc(totOut, outB); Inc(totBadAll, bad);
  end;
  for el := Low(TOpElem) to High(TOpElem) do
    if totCost[el] > 0 then Writeln(Format('  %-16s %10.0f bytes', [GetEnumName(TypeInfo(TOpElem), Ord(el)), totCost[el] / 8]));
  if totIn = 0 then totIn := 1;
  Writeln(Format('total %d -> %d  %.2f%%, %d frames wrong', [totIn, totOut, 100.0 * totOut / totIn, totBadAll]));
  if totBadAll > 0 then Halt(1);
end.
