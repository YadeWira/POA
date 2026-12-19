{ Reads every audio packet of the FLAC streams in the files given down to
  its fields and residuals, writes them back and checks the packet comes
  back byte for byte. Prints, per file, how many frames came back exact and
  how many could not be read. }
program test_flac;

{$I ../poa.inc}

uses SysUtils, Classes, poaogg, poaflac;

type
  TTape = class(TFlHook)
    V: array of Int64;
    Cnt, Pos: Integer;
    procedure Put(C: TFlCoder; var X: Int64);
    procedure Sym(C: TFlCoder; El: TFlElem; Ctx, Bits: Integer; var X: Int64); override;
    procedure Res(C: TFlCoder; var X: Int64); override;
  end;

procedure TTape.Put(C: TFlCoder; var X: Int64);
begin
  if not C.Encoding then
  begin
    if Cnt >= Length(V) then SetLength(V, 2 * Cnt + 1024);
    V[Cnt] := X;
    Inc(Cnt);
  end
  else begin X := V[Pos]; Inc(Pos); end;
end;

procedure TTape.Sym(C: TFlCoder; El: TFlElem; Ctx, Bits: Integer; var X: Int64);
begin Put(C, X); end;

procedure TTape.Res(C: TFlCoder; var X: Int64);
begin Put(C, X); end;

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
  info: TFlInfo;
  c: TFlCoder;
  tape: TTape;
  k, s, p, n, same, bad, firstBad, used: Integer;
  totSame, totBad: Integer;
  sameBytes, totBytes, tailBytes: Int64;
  msg: string;
  hl: Boolean; ln: Int64; lb: Integer;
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
      if st[s].Codec <> ocFlac then Continue;
      pks := OggStreamPackets(a, sc, st[s].Serial);
      if (Length(pks) < 1) or not FlacReadInfo(@pks[0][0], Length(pks[0]), info) then
      begin
        WriteLn(ParamStr(k), ': STREAMINFO not read');
        Continue;
      end;
      c := TFlCoder.Create(info);
      c.Hook := tape;
      for p := 1 to High(pks) do
      begin
        n := Length(pks[p]);
        if not FlacIsFrame(@pks[p][0], n) then Continue;
        Inc(totBytes, n);
        try
          tape.Cnt := 0; tape.Pos := 0;
          hl := c.HaveLast; ln := c.LastNum; lb := c.LastBlock;
          c.InitDecode(@pks[p][0], n);
          c.Frame;
          used := c.OutBytes;
          Inc(tailBytes, n - used);
          c.HaveLast := hl; c.LastNum := ln; c.LastBlock := lb;
          c.InitEncode(n);
          c.Frame;
          if (c.OutBytes = used) and (CompareByte(c.Out[0], pks[p][0], used) = 0) then
          begin
            Inc(same);
            Inc(sameBytes, n);
          end
          else raise EFlac.Create('differs');
        except
          on e: EFlac do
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
    ' bytes exact; ', tailBytes, ' bytes after the frames');
  if totBad > 0 then Halt(1);
end.
