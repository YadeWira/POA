{ Codes the packets of the Speex streams in each file with the model, then
  decodes them with a fresh model, writes each packet back and checks it is
  the original. Prints the packet bytes and the coded size, and the cost of
  each kind of field. }
program test_sxmodel;

{$I ../poa.inc}

uses SysUtils, Classes, Math, TypInfo, poaogg, poacm, poaspeex, poasxmodel;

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
  setup: TSxSetup;
  c: TSxCoder;
  m: TSxModel;
  ar: TArith;
  inB, outB, totIn, totOut: Int64;
  totBad: Integer;
  t0: QWord;
  tabBits: Integer;
  el: TSxElem;
  totCost: array[TSxElem] of Double;
begin
  FillChar(totCost, SizeOf(totCost), 0);
  tabBits := 20;
  if GetEnvironmentVariable('SXBITS') <> '' then tabBits := StrToInt(GetEnvironmentVariable('SXBITS'));
  totIn := 0; totOut := 0; totBad := 0;
  for k := 1 to ParamCount do
  begin
    a := LoadFile(ParamStr(k));
    OggScan(a, sc);
    st := OggStreams(a, sc);
    for s := 0 to High(st) do
    begin
      if st[s].Codec <> ocSpeex then Continue;
      pks := OggStreamPackets(a, sc, st[s].Serial);
      if (Length(pks) < 2) or not SpeexReadHeader(@pks[0][0], Length(pks[0]), setup) then Continue;
      c := TSxCoder.Create(setup);
      t0 := GetTickCount64;
      m := TSxModel.Create(tabBits);
      m.Stat := True;
      ar.InitEncode;
      m.Ac := @ar;
      c.Hook := m;
      inB := 0;
      for p := 2 + setup.Extra to High(pks) do
      begin
        if Length(pks[p]) = 0 then Continue;
        c.InitDecode(@pks[p][0], Length(pks[p]));
        c.Packet;
        Inc(inB, Length(pks[p]));
      end;
      coded := ar.Finish;
      for el := Low(TSxElem) to High(TSxElem) do totCost[el] := totCost[el] + m.Cost[el];
      m.Free;
      outB := Length(coded);
      bad := 0;
      if GetEnvironmentVariable('NODEC') = '' then
      begin
        m := TSxModel.Create(tabBits);
        ar.InitDecode(coded, 0);
        m.Ac := @ar;
        c.Hook := m;
        for p := 2 + setup.Extra to High(pks) do
        begin
          n := Length(pks[p]);
          if n = 0 then Continue;
          try
            c.InitEncode(n);
            c.Packet;
            if (c.OutBytes <> n) or (CompareByte(c.Out[0], pks[p][0], n) <> 0) then Inc(bad);
          except
            on ESpeex do Inc(bad);
          end;
        end;
        m.Free;
      end;
      WriteLn(Format('%-40s %9d -> %9d  %6.2f%%  bad %d  %.1fs',
        [ExtractFileName(ParamStr(k)), inB, outB, 100.0 * outB / Max(inB, 1), bad, (GetTickCount64 - t0) / 1000]));
      Inc(totIn, inB); Inc(totOut, outB); Inc(totBad, bad);
      c.Free;
    end;
  end;
  for el := Low(TSxElem) to High(TSxElem) do
    if totCost[el] > 0 then WriteLn(Format('  %-14s %10.0f bytes', [GetEnumName(TypeInfo(TSxElem), Ord(el)), totCost[el] / 8]));
  if totIn = 0 then totIn := 1;
  WriteLn(Format('total %d -> %d  %.2f%%, %d packets wrong', [totIn, totOut, 100.0 * totOut / totIn, totBad]));
  if totBad > 0 then Halt(1);
end.
