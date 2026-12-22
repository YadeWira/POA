{ Codes the packets of the FLAC streams in each file with the model, then
  decodes them with a fresh model, writes each packet back and checks it is
  the original. Prints the packet bytes and the coded size, and the cost of
  each kind of field. }
program test_flmodel;

{$I ../poa.inc}

uses SysUtils, Classes, Math, TypInfo, poaogg, poacm, poaflac, poaflpred, poaflmodel;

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
  k, s, p, bad, n: Integer;
  setup: TFlInfo;
  c: TFlCoder;
  m: TFlModel;
  ar: TArith;
  inB, outB, totIn, totOut: Int64;
  totBad: Integer;
  t0: QWord;
  tabBits, pass: Integer;
  isNew: Boolean;
  pr: TFlPred;
  el: TFlElem;
  totCost: array[TFlElem] of Double;
  costRes, costRaw: Double;
begin
  costRes := 0; costRaw := 0;
  FillChar(totCost, SizeOf(totCost), 0);
  tabBits := 20;
  if GetEnvironmentVariable('FLBITS') <> '' then tabBits := StrToInt(GetEnvironmentVariable('FLBITS'));
  totIn := 0; totOut := 0; totBad := 0;
  for k := 1 to ParamCount do
  begin
    a := LoadFile(ParamStr(k));
    OggScan(a, sc);
    st := OggStreams(a, sc);
    for s := 0 to High(st) do
    begin
      if st[s].Codec <> ocFlac then Continue;
      pks := OggStreamPackets(a, sc, st[s].Serial);
      if (Length(pks) < 1) or not FlacReadInfo(@pks[0][0], Length(pks[0]), setup) then Continue;
      { format 5's model, then the one format 4 is read with }
      for pass := 0 to 1 do
      begin
      isNew := pass = 0;
      c := TFlCoder.Create(setup);
      pr := TFlPred.Create;
      t0 := GetTickCount64;
      m := TFlModel.Create(tabBits, isNew); m.Pred := pr;
      m.Stat := True;
      ar.InitEncode;
      m.Ac := @ar;
      c.Hook := m;
      inB := 0;
      for p := 1 to High(pks) do
      begin
        if not FlacIsFrame(@pks[p][0], Length(pks[p])) then Continue;
        c.InitDecode(@pks[p][0], Length(pks[p]));
        c.Frame;
        Inc(inB, Length(pks[p]));
      end;
      coded := ar.Finish;
      for el := Low(TFlElem) to High(TFlElem) do totCost[el] := totCost[el] + m.Cost[el];
      costRes := costRes + m.CostRes; costRaw := costRaw + m.CostRaw;
      WriteLn(Format('  match: %d predicted, %d right', [m.MatchFlags, m.MatchHits]));
      m.Free;
      FreeAndNil(pr);
      outB := Length(coded);
      bad := 0;
      if GetEnvironmentVariable('NODEC') = '' then
      begin
        pr := TFlPred.Create;
        m := TFlModel.Create(tabBits, isNew); m.Pred := pr;
        ar.InitDecode(coded, 0);
        m.Ac := @ar;
        c.Hook := m;
        c.HaveLast := False;
        for p := 1 to High(pks) do
        begin
          n := Length(pks[p]);
          if not FlacIsFrame(@pks[p][0], n) then Continue;
          try
            c.InitEncode(n);
            c.Frame;
            if (c.OutBytes <> n) or (CompareByte(c.Out[0], pks[p][0], n) <> 0) then Inc(bad);
          except
            on EFlac do Inc(bad);
          end;
        end;
        m.Free;
        FreeAndNil(pr);
      end;
      WriteLn(Format('format %d ', [5 - pass]) + Format('%-40s %9d -> %9d  %6.2f%%  bad %d  %.1fs',
        [ExtractFileName(ParamStr(k)), inB, outB, 100.0 * outB / Max(inB, 1), bad, (GetTickCount64 - t0) / 1000]));
      Inc(totIn, inB); Inc(totOut, outB); Inc(totBad, bad);
      c.Free;
      end;
    end;
  end;
  for el := Low(TFlElem) to High(TFlElem) do
    if totCost[el] > 0 then WriteLn(Format('  %-14s %10.0f bytes', [GetEnumName(TypeInfo(TFlElem), Ord(el)), totCost[el] / 8]));
  WriteLn(Format('  residual lengths %10.0f bytes, other bits %10.0f bytes', [costRes / 8, costRaw / 8]));
  if totIn = 0 then totIn := 1;
  WriteLn(Format('total %d -> %d  %.2f%%, %d frames wrong', [totIn, totOut, 100.0 * totOut / totIn, totBad]));
  if totBad > 0 then Halt(1);
end.
