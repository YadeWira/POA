{ poalast's large blocks, taken from the system one by one: threads that take,
  grow, cut and free them at once, more of them than there are entries for,
  with small ones between. What a block holds has to stay, new arrays have to
  be zeros, and a block freed on another thread is as good. }
program test_big;

{$mode objfpc}{$H+}

uses
  {$ifdef unix}cthreads,{$endif} poalast, SysUtils, Classes;

const
  MB = 1 shl 20;
  THREADS = {$ifdef cpu64}4{$else}2{$endif};
  KEEP = 2;
  ROUNDS = 30;

type
  TWork = class(TThread)
    Seed: LongWord;
    Bad: Integer;
    function Rnd(n: LongWord): LongWord;
    procedure Execute; override;
  end;

var
  Fail: Integer = 0;
  Left: TBytes;     { one thread's, freed by another }

function TWork.Rnd(n: LongWord): LongWord;
begin
  Seed := LongWord((QWord(Seed) * 1103515245 + 12345) and $FFFFFFFF);
  Result := (Seed shr 8) mod n;
end;

{ a mark in every 256 KB, so that few pages are touched }
procedure Mark(var a: TBytes; from: SizeInt; v: Byte);
var
  i: SizeInt;
begin
  i := from;
  while i < Length(a) do
  begin
    a[i] := v xor Byte(i shr 18);
    Inc(i, 1 shl 18);
  end;
  if Length(a) > from then a[High(a)] := v;
end;

function Marked(const a: TBytes; upto: SizeInt; v: Byte): Boolean;
var
  i: SizeInt;
begin
  Result := True;
  i := 0;
  while i < upto - 1 do
  begin
    if a[i] <> v xor Byte(i shr 18) then Exit(False);
    Inc(i, 1 shl 18);
  end;
end;

function Zeros(const a: TBytes; from: SizeInt): Boolean;
var
  i: SizeInt;
begin
  Result := True;
  i := from;
  while i < Length(a) do
  begin
    if a[i] <> 0 then Exit(False);
    Inc(i, 65521);
  end;
end;

procedure TWork.Execute;
var
  b: array[0..KEEP - 1] of TBytes;
  small: array[0..63] of TBytes;
  v: array[0..KEEP - 1] of Byte;
  r, k: Integer;
  n, was: SizeInt;
begin
  FillChar(v, SizeOf(v), 0);
  for k := 0 to KEEP - 1 do b[k] := nil;
  for k := 0 to 63 do small[k] := nil;
  try
    for r := 1 to ROUNDS do
    begin
      k := Rnd(KEEP);
      { 1 to 100 MB: on both sides of the limit }
      n := SizeInt(1 + Rnd(100)) * MB + SizeInt(Rnd(5000));
      was := Length(b[k]);
      if (was > 0) and (Rnd(4) = 0) then
      begin
        b[k] := nil;
        was := 0;
      end;
      if was > n then was := n;
      SetLength(b[k], n);
      if not Marked(b[k], was, v[k]) then Inc(Bad);
      if not Zeros(b[k], was) then Inc(Bad);
      v[k] := Byte(Rnd(255) + 1);
      Mark(b[k], 0, v[k]);
      SetLength(small[Rnd(64)], 100 + Rnd(100000));
    end;
    for k := 0 to KEEP - 1 do
      if not Marked(b[k], Length(b[k]) - 1, v[k]) then Inc(Bad);
  except
    on E: Exception do Inc(Bad);
  end;
end;

type
  TLeave = class(TThread)
    procedure Execute; override;
  end;

procedure TLeave.Execute;
begin
  SetLength(Left, 100 * MB + 1);
  Mark(Left, 0, 7);
end;

var
  t: array[0..THREADS - 1] of TWork;
  l: TLeave;
  many: array[0..{$ifdef cpu64}17{$else}7{$endif}] of TBytes;
  i: Integer;
begin
  for i := 0 to THREADS - 1 do
  begin
    t[i] := TWork.Create(True);
    t[i].Seed := 1000 + i;
    t[i].Start;
  end;
  for i := 0 to THREADS - 1 do
  begin
    t[i].WaitFor;
    Inc(Fail, t[i].Bad);
    t[i].Free;
  end;
  l := TLeave.Create(False);
  l.WaitFor;
  l.Free;
  if not Marked(Left, Length(Left) - 1, 7) then Inc(Fail);
  { cut to less than the limit, grown again, freed here }
  SetLength(Left, 3 * MB);
  SetLength(Left, 90 * MB);
  if not Marked(Left, 3 * MB, 7) or not Zeros(Left, 3 * MB) then Inc(Fail);
  Left := nil;
  { more at once than there are entries }
  for i := 0 to High(many) do
  begin
    SetLength(many[i], 64 * MB + i);
    Mark(many[i], 0, i + 1);
  end;
  for i := 0 to High(many) do
  begin
    if not Marked(many[i], Length(many[i]) - 1, i + 1) then Inc(Fail);
    many[i] := nil;
  end;
  if Fail > 0 then
  begin
    WriteLn('FAIL: test_big, ', Fail);
    Halt(1);
  end;
  WriteLn('test_big: large blocks on ', THREADS, ' threads, all as written');
end.
