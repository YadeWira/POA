{ Reads every audio packet of the Speex streams in the files given down to
  its fields, writes the fields back and checks the packet comes back byte
  for byte. Prints, per file, how many packets came back exact and how many
  could not be read, and the bits each kind of field took. }
program test_speex;

{$I ../poa.inc}

uses SysUtils, Classes, TypInfo, poaogg, poaspeex;

type
  TTape = class(TSxHook)
    V: array of LongInt;
    Cnt, Pos: Integer;
    Last: Int64;
    Cost: array[TSxElem] of Int64;
    procedure Sym(Coder: TSxCoder; El: TSxElem; Ctx: LongInt; Range: LongWord;
      var X: LongInt); override;
  end;

procedure TTape.Sym(Coder: TSxCoder; El: TSxElem; Ctx: LongInt; Range: LongWord;
  var X: LongInt);
begin
  if not Coder.Encoding then
  begin
    if Cnt >= Length(V) then SetLength(V, 2 * Cnt + 256);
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
  setup: TSxSetup;
  c: TSxCoder;
  tape: TTape;
  k, s, p, n, same, bad, firstBad: Integer;
  totSame, totBad: Integer;
  sameBytes, totBytes, tailBytes: Int64;
  msg: string;
  el: TSxElem;
begin
  totSame := 0; totBad := 0; sameBytes := 0; totBytes := 0; tailBytes := 0;
  tape := TTape.Create;
  for k := 1 to ParamCount do
  begin
    a := LoadFile(ParamStr(k));
    OggScan(a, sc);
    st := OggStreams(a, sc);
    same := 0; bad := 0; firstBad := -1; msg := '';
    for s := 0 to High(st) do
    begin
      if st[s].Codec <> ocSpeex then Continue;
      pks := OggStreamPackets(a, sc, st[s].Serial);
      if (Length(pks) < 2) or not SpeexReadHeader(@pks[0][0], Length(pks[0]), setup) then
      begin
        WriteLn(ParamStr(k), ': header not read');
        Continue;
      end;
      c := TSxCoder.Create(setup);
      c.Hook := tape;
      for p := 2 + setup.Extra to High(pks) do
      begin
        n := Length(pks[p]);
        Inc(totBytes, n);
        if n = 0 then Continue;
        try
          tape.Cnt := 0; tape.Pos := 0; tape.Last := 0;
          c.InitDecode(@pks[p][0], n);
          c.Packet;
          Inc(tailBytes, n - c.OutBytes);
          c.InitEncode(n);
          c.Packet;
          if CompareByte(c.Out[0], pks[p][0], c.OutBytes) = 0 then
          begin
            Inc(same);
            Inc(sameBytes, n);
          end
          else raise ESpeex.Create('differs');
        except
          on e: ESpeex do
          begin
            Inc(bad);
            if firstBad < 0 then begin firstBad := p; msg := e.Message; end;
          end;
        end;
      end;
      c.Free;
    end;
    Write(ExtractFileName(ParamStr(k)), ': ', same, ' exact, ', bad, ' unread');
    if firstBad >= 0 then Write(' (first: packet ', firstBad, ', ', msg, ')');
    WriteLn;
    Inc(totSame, same); Inc(totBad, bad);
  end;
  WriteLn('total: ', totSame, ' exact, ', totBad, ' unread; ', sameBytes, ' of ', totBytes,
    ' bytes exact; ', tailBytes, ' bytes after the fields');
  for el := Low(TSxElem) to High(TSxElem) do
    if tape.Cost[el] > 0 then
      WriteLn('  ', GetEnumName(TypeInfo(TSxElem), Ord(el)), ': ', tape.Cost[el] div 8, ' bytes');
  if totBad > 0 then Halt(1);
end.
