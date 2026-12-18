{ Reads every CELT-only frame of the Opus streams in the files given down
  to its symbols, writes the symbols back with the range encoder and checks
  the frame comes back byte for byte. Prints, per file, how many frames
  came back exact, how many differ and how many could not be read. }
program test_opus;

{$I ../poa.inc}

uses SysUtils, Classes, TypInfo, poaogg, poaopus;

type
  { Stores the symbols when reading, gives them back when writing. }
  TTape = class(TOpHook)
    V: array of LongInt;
    Cnt, Pos: Integer;
    Last: LongWord;
    Cost: array[TOpElem] of Int64;
    procedure Put(x: LongInt);
    procedure Sym(Coder: TOpCoder; El: TOpElem; Band, Info: Integer;
      Range: LongWord; var X: LongInt); override;
    procedure Pulses(Coder: TOpCoder; Band, Depth, N, K: Integer;
      var Y: array of LongInt); override;
  end;

procedure TTape.Put(x: LongInt);
begin
  if Cnt >= Length(V) then SetLength(V, 2 * Cnt + 256);
  V[Cnt] := x;
  Inc(Cnt);
end;

procedure TTape.Sym(Coder: TOpCoder; El: TOpElem; Band, Info: Integer;
  Range: LongWord; var X: LongInt);
begin
  if not Coder.Encoding then
  begin
    Put(X);
    Inc(Cost[El], Int64(Coder.TellFrac) - Int64(Last));
    Last := Coder.TellFrac;
  end
  else begin X := V[Pos]; Inc(Pos); end;
end;

procedure TTape.Pulses(Coder: TOpCoder; Band, Depth, N, K: Integer; var Y: array of LongInt);
var
  j: Integer;
begin
  if not Coder.Encoding then
  begin
    Inc(Cost[oePulses], Int64(Coder.TellFrac) - Int64(Last));
    Last := Coder.TellFrac;
  end;
  for j := 0 to N - 1 do
    if not Coder.Encoding then Put(Y[j])
    else begin Y[j] := V[Pos]; Inc(Pos); end;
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
  a: TBytes;
  sc: TOggScan;
  st: TOggStreams;
  pks: TPacketList;
  fr: TOpFrames;
  dec, enc: TOpCoder;
  tape: TTape;
  k, s, p, f, same, differ, bad, other, firstBad: Integer;
  totSame, totDiffer, totBad, totOther: Integer;
  sameBytes, totBytes: Int64;
  msg: string;
  el: TOpElem;
begin
  totSame := 0; totDiffer := 0; totBad := 0; totOther := 0;
  sameBytes := 0; totBytes := 0;
  dec := TOpCoder.Create;
  enc := TOpCoder.Create;
  tape := TTape.Create;
  for k := 1 to ParamCount do
  begin
    a := LoadFile(ParamStr(k));
    OggScan(a, sc);
    st := OggStreams(a, sc);
    same := 0; differ := 0; bad := 0; other := 0; firstBad := -1; msg := '';
    for s := 0 to High(st) do
    begin
      if st[s].Codec <> ocOpus then Continue;
      pks := OggStreamPackets(a, sc, st[s].Serial);
      for p := 2 to High(pks) do
      begin
        if (Length(pks[p]) = 0) or not OpusFrames(pks[p], Length(pks[p]), fr) then
        begin Inc(other); Continue; end;
        for f := 0 to fr.Count - 1 do
        begin
          Inc(totBytes, fr.Lens[f]);
          if not OpusIsCelt(fr.Toc) or (fr.Lens[f] <= 1) then begin Inc(other); Continue; end;
          try
            tape.Cnt := 0; tape.Pos := 0;
            dec.Hook := tape;
            dec.InitDecode(pks[p][fr.Offs[f]], fr.Lens[f]);
            dec.LM := OpusCeltLM(fr.Toc);
            if OpusStereo(fr.Toc) then dec.Chans := 2 else dec.Chans := 1;
            dec.StartBand := 0;
            dec.EndBand := OpusCeltEnd(fr.Toc);
            tape.Last := dec.TellFrac;
            CeltFrame(dec);
            if dec.Tell > 8 * fr.Lens[f] then raise EOpus.Create('frame overrun');
            enc.Hook := tape;
            enc.InitEncode(fr.Lens[f]);
            enc.LM := dec.LM; enc.Chans := dec.Chans;
            enc.StartBand := 0; enc.EndBand := dec.EndBand;
            CeltFrame(enc);
            enc.Done;
            if tape.Pos <> tape.Cnt then raise EOpus.Create('symbol count');
            if (not enc.Err) and CompareMem(@enc.Buf[0], @pks[p][fr.Offs[f]], fr.Lens[f]) then
            begin
              Inc(same);
              Inc(sameBytes, fr.Lens[f]);
            end
            else
            begin
              Inc(differ);
              if firstBad < 0 then firstBad := p;
            end;
          except
            on e: Exception do
            begin
              Inc(bad);
              if msg = '' then msg := Format(' (packet %d: %s)', [p, e.Message]);
            end;
          end;
        end;
      end;
    end;
    Writeln(Format('%-60s same %6d  differ %5d (first %d)  unreadable %4d  not CELT %4d%s',
      [ExtractFileName(ParamStr(k)), same, differ, firstBad, bad, other, msg]));
    Inc(totSame, same); Inc(totDiffer, differ); Inc(totBad, bad); Inc(totOther, other);
  end;
  for el := Low(TOpElem) to High(TOpElem) do
    if tape.Cost[el] <> 0 then
      Writeln(Format('  %-16s %10d bytes', [GetEnumName(TypeInfo(TOpElem), Ord(el)), tape.Cost[el] div 64]));
  Writeln(Format('total: same %d, differ %d, unreadable %d, not CELT %d; exact bytes %d of %d',
    [totSame, totDiffer, totBad, totOther, sameBytes, totBytes]));
  if (totDiffer > 0) or (totBad > 0) then Halt(1);
end.
