{ poa1, the zpaq-std plugin's codec (pas/plugin/poa1stream.pas): every
  file given goes through Poa1Encode and back through Poa1Decode, byte for
  byte, and its query's H and M stay within the limits; a file poa1 does
  not take is refused (and says so). With a folder after -seg, each
  stream is also written there as a zpaq-std segment (u32 size, then the
  stream: <name>.seg) with the query's $3 | $4 << 8 (<name>.args), for
  tools/zpaql/test_poadec.py.

    test_poa1 [-seg <dir>] <file> ... }
program test_poa1;

{$mode objfpc}{$H+}

uses SysUtils, Classes, poaformat, poa1stream;

function LoadFile(const name: string): TBytes;
var fs: TFileStream;
begin
  Result := nil;
  fs := TFileStream.Create(name, fmOpenRead or fmShareDenyWrite);
  try
    SetLength(Result, fs.Size);
    if fs.Size > 0 then fs.ReadBuffer(Result[0], fs.Size);
  finally
    fs.Free;
  end;
end;

procedure SaveFile(const name: string; const a: TBytes);
var fs: TFileStream;
begin
  fs := TFileStream.Create(name, fmCreate);
  try
    if Length(a) > 0 then fs.WriteBuffer(a[0], Length(a));
  finally
    fs.Free;
  end;
end;

var
  i, first, taken, refused, fails: Integer;
  segDir, name: string;
  a, stream, back, seg: TBytes;
  args: Int64;
  inSum, outSum: Int64;
  sl: TStringList;
begin
  segDir := '';
  first := 1;
  if (ParamCount >= 2) and (ParamStr(1) = '-seg') then
  begin
    segDir := ParamStr(2);
    ForceDirectories(segDir);
    first := 3;
  end;
  taken := 0; refused := 0; fails := 0; inSum := 0; outSum := 0;
  for i := first to ParamCount do
  begin
    name := ParamStr(i);
    a := LoadFile(name);
    try
      if not Poa1Encode(a, stream) then
      begin
        if PoaPluginTakes(a) = 1 then
        begin
          WriteLn(ExtractFileName(name), ': taken by detect, refused by compress');
          Inc(fails);
        end
        else
          Inc(refused);
        Continue;
      end;
      args := Poa1Args(stream);
      if (args < 0) or ((args and 255) > POA1_MAX_PH) or ((args shr 8) > POA1_MAX_PM) then
      begin
        WriteLn(ExtractFileName(name), ': query out of range: ', args);
        Inc(fails);
        Continue;
      end;
      back := Poa1Decode(stream, Length(a));
      if (Length(back) <> Length(a)) or ((Length(a) > 0) and not CompareMem(@a[0], @back[0], Length(a))) then
      begin
        WriteLn(ExtractFileName(name), ': does not come back');
        Inc(fails);
        Continue;
      end;
      Inc(taken);
      Inc(inSum, Length(a));
      Inc(outSum, Length(stream));
      if segDir <> '' then
      begin
        seg := nil;
        SetLength(seg, 4 + Length(stream));
        seg[0] := Length(a) and 255;
        seg[1] := (Length(a) shr 8) and 255;
        seg[2] := (Length(a) shr 16) and 255;
        seg[3] := (Length(a) shr 24) and 255;
        Move(stream[0], seg[4], Length(stream));
        SaveFile(IncludeTrailingPathDelimiter(segDir) + ChangeFileExt(ExtractFileName(name), '') + '.seg', seg);
        sl := TStringList.Create;
        try
          sl.Add(IntToStr(args));
          sl.SaveToFile(IncludeTrailingPathDelimiter(segDir) + ChangeFileExt(ExtractFileName(name), '') + '.args');
        finally
          sl.Free;
        end;
      end;
    except
      on e: Exception do
      begin
        WriteLn(ExtractFileName(name), ': ', e.Message);
        Inc(fails);
      end;
    end;
  end;
  if taken = 0 then
  begin
    WriteLn('poa1: no file taken');
    Halt(1);
  end;
  WriteLn(Format('poa1: %d files back byte for byte (%.2f%%), %d not taken, %d failures',
    [taken, 100.0 * outSum / inSum, refused, fails]));
  if fails > 0 then Halt(1);
end.
