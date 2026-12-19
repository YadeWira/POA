{ Codes the frames of the Theora streams in each file with the model, then
  decodes them with a fresh model, writes each frame back and checks it is
  the original. Prints the frame bytes and the coded size, and the cost of
  each kind of symbol. }
program test_thmodel;

{$I ../poa.inc}

uses SysUtils, Classes, Math, TypInfo, poaogg, poacm, poatheora, poathmodel;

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
  a, coded: TBytes;
  sc: TOggScan;
  st: TOggStreams;
  pks: TPacketList;
  frames: array of Integer;
  nfr, k, s, p, i, bad, n: Integer;
  setup: TThSetup;
  c: TThCoder;
  m: TThModel;
  ar: TArith;
  inB, outB, totIn, totOut: Int64;
  totBad: Integer;
  t0: QWord;
  tabBits: Integer;
  el: TThElem;
  totCost: array[TThElem] of Double;
begin
  FillChar(totCost, SizeOf(totCost), 0);
  tabBits := 22;
  if GetEnvironmentVariable('THBITS') <> '' then tabBits := StrToInt(GetEnvironmentVariable('THBITS'));
  totIn := 0; totOut := 0; totBad := 0;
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
      setup := TThSetup.Create;
      if not (setup.ReadIdent(pks[0][0], Length(pks[0])) and setup.ReadSetup(pks[2][0], Length(pks[2]))) then
      begin setup.Free; Continue; end;
      c := TThCoder.Create(setup);
      { the frames the reader takes }
      nfr := 0; frames := nil;
      SetLength(frames, Length(pks));
      for p := 3 to High(pks) do
        if Length(pks[p]) > 0 then
        try
          c.Hook := nil;
          frames[nfr] := p;
          Inc(nfr);
        except
        end;
      t0 := GetTickCount64;
      m := TThModel.Create(tabBits);
      m.Stat := True;
      ar.InitEncode;
      m.Ac := @ar;
      c.Hook := m;
      inB := 0;
      i := 0;
      while i < nfr do
      begin
        p := frames[i];
        try
          c.InitDecode(@pks[p][0], Length(pks[p]));
          m.StartFrame(c);
          c.Frame;
          m.EndFrame(c);
          Inc(inB, Length(pks[p]));
          Inc(i);
        except
          on e: ETheora do
          begin
            { not a frame the reader takes: an error here, since the model
              has already coded part of it }
            WriteLn('frame ', p, ' not read: ', e.Message);
            Halt(2);
          end;
        end;
      end;
      coded := ar.Finish;
      for el := Low(TThElem) to High(TThElem) do totCost[el] := totCost[el] + m.Cost[el];
      m.Free;
      outB := Length(coded);
      bad := 0;
      if GetEnvironmentVariable('NODEC') = '' then
      begin
        m := TThModel.Create(tabBits);
        ar.InitDecode(coded, 0);
        m.Ac := @ar;
        c.Hook := m;
        for i := 0 to nfr - 1 do
        begin
          p := frames[i];
          n := Length(pks[p]);
          try
            c.InitEncode(n);
            m.StartFrame(c);
            c.Frame;
            m.EndFrame(c);
            if (c.OutBytes < n) then Move(pks[p][c.OutBytes], c.Out[c.OutBytes], n - c.OutBytes);
            if not c.TailZero or (CompareByte(c.Out[0], pks[p][0], n) <> 0) then Inc(bad);
          except
            on ETheora do Inc(bad);
          end;
        end;
        m.Free;
      end;
      WriteLn(Format('%-40s %9d -> %9d  %6.2f%%  bad %d  %.1fs',
        [ExtractFileName(ParamStr(k)), inB, outB, 100.0 * outB / Max(inB, 1), bad, (GetTickCount64 - t0) / 1000]));
      Inc(totIn, inB); Inc(totOut, outB); Inc(totBad, bad);
      c.Free; setup.Free;
    end;
  end;
  for el := Low(TThElem) to High(TThElem) do
    if totCost[el] > 0 then WriteLn(Format('  %-14s %10.0f bytes', [GetEnumName(TypeInfo(TThElem), Ord(el)), totCost[el] / 8]));
  if totIn = 0 then totIn := 1;
  WriteLn(Format('total %d -> %d  %.2f%%, %d frames wrong', [totIn, totOut, 100.0 * totOut / totIn, totBad]));
  if totBad > 0 then Halt(1);
end.
