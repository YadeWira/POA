{ The fuzzing target (tools/fuzz/README.md): one input file, one mode.

    fuzz_poa d <file>   decode it as a .poa (64 MiB of output at most)
    fuzz_poa e <file>   encode it as an Ogg file, decode that, compare
    fuzz_poa p <file>   the same through the zpaq-std plugin's stream
    fuzz_poa i <file>   decode it as an IMA ADPCM stream (poaima)
    fuzz_poa j <file>   encode it as IMA ADPCM (one channel or two, by its
                        first byte), decode that, compare

  What a damaged input may do: be refused (EPoaFormat; EOutOfMemory, past
  the memory the fuzzer allows). Anything else (a range or overflow
  check, an access violation, a .poa that does not give back its input)
  is a bug: the program aborts (SIGABRT), which the fuzzer records as a
  crash. Built without POA_FAST, so every range and overflow check is on. }
program fuzz_poa;

{$I ../poa.inc}

uses {$ifdef unix}cthreads,{$endif} SysUtils, Classes, BaseUnix, poacm, poaformat, poaima;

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

procedure Bug(const why: string);
begin
  WriteLn(StdErr, 'BUG: ', why);
  Flush(StdErr);
  FpKill(FpGetPid, SIGABRT);
  Halt(134);
end;

function Same(const a, b: TBytes): Boolean;
begin
  Result := (Length(a) = Length(b)) and
    ((Length(a) = 0) or CompareMem(@a[0], @b[0], Length(a)));
end;

var
  mode: string;

{ One input: the fuzzer's persistent mode calls it over and over (its
  address is AFL_FRIDA_PERSISTENT_ADDR, tools/fuzz/run.sh) }
procedure FuzzOne; cdecl;
var
  a, c, back: TBytes;
  st: TPoaStats;
begin
  a := LoadFile(ParamStr(2));
  try
    if mode = 'd' then
      back := PoaDecodeData(a, 64 shl 20)
    else if mode = 'e' then
    begin
      c := PoaEncode(a, st);
      back := PoaDecode(c);
      if not Same(a, back) then Bug('the .poa does not give back its input');
    end
    else if mode = 'p' then
    begin
      if PoaPluginTakes(a) > 0 then
        if PoaPluginEncode(a, c) then
        begin
          back := PoaPluginDecode(c, Length(a));
          if not Same(a, back) then Bug('the plugin''s stream does not give back its input');
        end;
    end
    else if mode = 'i' then
    begin
      if ImaSize(a) <= 1 shl 20 then back := ImaDecode(a);
    end
    else if mode = 'j' then
    begin
      if (Length(a) > 0) and ImaEncode(a, 1 + a[0] and 1, c) then
        if not Same(a, ImaDecode(c)) then Bug('the IMA stream does not give back its input');
    end;
  except
    on e: EImaVersion do ;
    on e: EPoaFormat do
      if (mode <> 'd') and (mode <> 'i') then Bug('refused its own output or input: ' + e.Message);
    on e: EOutOfMemory do ;
    on e: Exception do
    begin
      DumpExceptionBackTrace(StdErr);
      Bug(e.ClassName + ': ' + e.Message);
    end;
  end;
end;

exports FuzzOne name 'fuzz_one';

begin
  if (ParamCount <> 2) or ((ParamStr(1) <> 'd') and (ParamStr(1) <> 'e') and (ParamStr(1) <> 'p') and (ParamStr(1) <> 'i') and (ParamStr(1) <> 'j')) then
  begin
    WriteLn(StdErr, 'usage: fuzz_poa d|e|p|i|j <file>');
    Halt(2);
  end;
  mode := ParamStr(1);
  FuzzOne;
end.
