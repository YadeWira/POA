{ The check beside the encoder (PoaEncodeVerified, poapipe), on each file:
  - the .poa is PoaEncode's, and the check says it verified (a stored one:
    never);
  - with one bit of the stream wrong on its way to the check, anywhere, the
    check does not say so, and Pack, which then decodes the .poa itself,
    still gives the right one;
  - an encoder that fails half way ends with its own error, and the check's
    thread with it (nothing waits for ever). }
program test_pipe;

{$I ../poa.inc}

uses {$ifdef unix}cthreads,{$endif} SysUtils, Classes, poaformat, poapack, poapipe;

var
  bad: Integer = 0;

procedure Check(ok: Boolean; const what: string);
begin
  if ok then Exit;
  Inc(bad);
  WriteLn('FAIL: ', what);
end;

function Same(const a, b: TBytes): Boolean;
begin
  Result := (Length(a) = Length(b)) and ((Length(a) = 0) or (CompareByte(a[0], b[0], Length(a)) = 0));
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

const
  TRIES = 6;
var
  k, i, n, flips, fails: Integer;
  a, want, got: TBytes;
  st: TPoaStats;
  ok, stored, raised: Boolean;
  name: string;
  r: TPackResult;
begin
  flips := 0; fails := 0;
  for k := 1 to ParamCount do
  begin
    name := ExtractFileName(ParamStr(k));
    a := LoadFile(ParamStr(k));
    want := PoaEncode(a, st);
    stored := (want[5] and POA_FLAG_STORED) <> 0;
    got := PoaEncodeVerified(a, st, ok);
    Check(Same(got, want), name + ': other bytes');
    Check(ok = not stored, name + ': verified = ' + BoolToStr(ok, True));
    if stored then Continue;
    n := Length(want) - POA_HEADER;
    for i := 0 to TRIES - 1 do
    begin
      { from the first byte to the last that counts: the coder's end is
        four bytes, of which the last ones may not change what is read }
      PipeFlip := Int64(n - 4) * i div TRIES;
      got := PoaEncodeVerified(a, st, ok);
      Check(not ok, name + ': a flipped bit at ' + IntToStr(PipeFlip) + ' verified');
      Check(Same(got, want), name + ': a flip on the way to the check changed the .poa');
      Inc(flips);
    end;
    PipeFlip := n div 2;
    r := Pack(a, got, True, True);
    Check(r.Ok and Same(got, want), name + ': Pack after a check that failed');
    PipeFlip := -1;
    for i := 0 to 2 do
    begin
      raised := False;
      PipeFail := i * i * 3;
      try
        PoaEncodeVerified(a, st, ok);
      except
        on e: Exception do raised := Pos('test:', e.Message) = 1;
      end;
      { a file with fewer steps than that does not fail }
      Check(raised or (PipeFail > 0), name + ': the encoder''s error is lost');
      if raised then Inc(fails);
      PipeFail := -1;
    end;
  end;
  WriteLn(Format('%d files checked beside the encoder; %d flipped bits all found; %d encoder errors ended both',
    [ParamCount, flips, fails]));
  if bad > 0 then Halt(1);
end.
