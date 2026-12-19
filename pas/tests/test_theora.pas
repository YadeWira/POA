{ Reads every frame of the Theora streams in the files given down to its
  symbols, writes the symbols back with Theora's codes and checks the frame
  comes back byte for byte. Prints, per file, how many frames came back
  exact, how many differ and how many could not be read, and the bits each
  kind of symbol took. }
program test_theora;

{$I ../poa.inc}

uses SysUtils, Classes, TypInfo, poaogg, poatheora;

type
  { Stores the symbols when reading, gives them back when writing. }
  TTape = class(TThHook)
    V: array of LongInt;
    Cnt, Pos: Integer;
    Last: Int64;
    Cost: array[TThElem] of Int64;
    procedure Sym(Coder: TThCoder; El: TThElem; Ctx: LongInt; Range: LongWord;
      var X: LongInt); override;
  end;

procedure TTape.Sym(Coder: TThCoder; El: TThElem; Ctx: LongInt; Range: LongWord;
  var X: LongInt);
begin
  if not Coder.Encoding then
  begin
    if Cnt >= Length(V) then SetLength(V, 2 * Cnt + 4096);
    V[Cnt] := X;
    Inc(Cnt);
    Inc(Cost[El], Coder.Pos - Last);
    Last := Coder.Pos;
  end
  else begin X := V[Pos]; Inc(Pos); end;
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
  setup: TThSetup;
  dec, enc: TThCoder;
  tape: TTape;
  k, s, p, n, same, differ, bad, empty, firstBad: Integer;
  totSame, totDiffer, totBad: Integer;
  sameBytes, totBytes, tailBytes: Int64;
  msg: string;
  el: TThElem;
  ok: Boolean;
  t0: QWord;
begin
  totSame := 0; totDiffer := 0; totBad := 0;
  sameBytes := 0; totBytes := 0; tailBytes := 0;
  tape := TTape.Create;
  t0 := GetTickCount64;
  for k := 1 to ParamCount do
  begin
    a := LoadFile(ParamStr(k));
    OggScan(a, sc);
    st := OggStreams(a, sc);
    same := 0; differ := 0; bad := 0; empty := 0; firstBad := -1; msg := '';
    for s := 0 to High(st) do
    begin
      if st[s].Codec <> ocTheora then Continue;
      pks := OggStreamPackets(a, sc, st[s].Serial);
      if Length(pks) < 3 then Continue;
      setup := TThSetup.Create;
      ok := setup.ReadIdent(pks[0][0], Length(pks[0])) and
        (TheoraHeaderType(@pks[2][0], Length(pks[2])) = $82) and
        setup.ReadSetup(pks[2][0], Length(pks[2]));
      if not ok then
      begin
        WriteLn(ParamStr(k), ': serial ', st[s].Serial, ': headers not read');
        setup.Free;
        Continue;
      end;
      dec := TThCoder.Create(setup);
      enc := TThCoder.Create(setup);
      dec.Hook := tape; enc.Hook := tape;
      for p := 3 to High(pks) do
      begin
        n := Length(pks[p]);
        Inc(totBytes, n);
        if n = 0 then begin Inc(empty); Continue; end;
        try
          tape.Cnt := 0; tape.Pos := 0; tape.Last := 0;
          dec.InitDecode(@pks[p][0], n);
          dec.Frame;
          if n > dec.OutBytes then Inc(tailBytes, n - dec.OutBytes);
          enc.InitEncode(n);
          enc.Frame;
          if enc.OutBytes <> dec.OutBytes then raise ETheora.Create('size differs');
          if not enc.TailZero then raise ETheora.Create('bits past the end');
          if n > dec.OutBytes then Move(pks[p][dec.OutBytes], enc.Out[dec.OutBytes], n - dec.OutBytes);
          if CompareByte(enc.Out[0], pks[p][0], n) = 0 then
          begin
            Inc(same);
            Inc(sameBytes, n);
          end
          else
          begin
            Inc(differ);
            if firstBad < 0 then begin firstBad := p; msg := 'differs'; end;
          end;
        except
          on e: ETheora do
          begin
            Inc(bad);
            if firstBad < 0 then begin firstBad := p; msg := e.Message; end;
          end;
        end;
      end;
      dec.Free; enc.Free; setup.Free;
    end;
    Write(ExtractFileName(ParamStr(k)), ': ', same, ' exact, ', differ, ' differ, ',
      bad, ' unread, ', empty, ' empty');
    if firstBad >= 0 then Write(' (first: packet ', firstBad, ', ', msg, ')');
    WriteLn;
    Inc(totSame, same); Inc(totDiffer, differ); Inc(totBad, bad);
  end;
  WriteLn('total: ', totSame, ' exact, ', totDiffer, ' differ, ', totBad, ' unread; ',
    sameBytes, ' of ', totBytes, ' bytes exact; ', tailBytes, ' bytes after the symbols; ',
    (GetTickCount64 - t0), ' ms');
  for el := Low(TThElem) to High(TThElem) do
    if tape.Cost[el] > 0 then
      WriteLn('  ', GetEnumName(TypeInfo(TThElem), Ord(el)), ': ', tape.Cost[el] div 8, ' bytes');
end.
