{ A coded stream handed from the encoder to a decoder that checks it while
  it is still being written (poaformat, PoaEncodeVerified).

  Both walk the stream in the same steps (a packet, a page): Step is
  called at the same points of the two. The arithmetic coder never goes
  back on a byte it has written, so after a step its bytes are final. The
  decoder reads 4 bytes ahead of where the encoder was, so it starts a step
  only when the bytes up to that step's end and 8 more are here, or the
  stream is complete; meanwhile it sleeps. It never sees a byte missing
  that the stream has, so it does what it would with the whole stream.

  Bytes are handed over in lots that grow with the stream (a sixteenth of
  it), each copied under a lock: the two threads share no buffer. }
unit poapipe;

{$I poa.inc}
{$ifopt R-}{$fatal poapipe: range checks ($R+) are mandatory}{$endif}
{$ifopt Q-}{$fatal poapipe: overflow checks ($Q+) are mandatory}{$endif}

interface

uses SysUtils, poacm;

type
  { the encoder gave up: nothing to check }
  EPipeStopped = class(EPoaFormat);

  TCodedPipe = class
  public
    constructor Create;
    destructor Destroy; override;
    { the encoder, at each step; then Close with every byte, or Stop }
    procedure Wrote(const buf: TBytes; used: SizeInt);
    procedure Close(const body: TBytes);
    procedure Stop;
    { the decoder, at each step: buf made longer with what has come }
    procedure Need(var buf: TBytes);
    { the decoder, at its end: every byte there is }
    procedure Rest(var buf: TBytes);
  private
    lock: TRTLCriticalSection;
    more: PRTLEvent;
    { under the lock }
    data: TBytes;
    dataLen: SizeInt;
    ends: array of SizeInt;     { where each step started }
    endsLen: SizeInt;
    closed, stopped: Boolean;
    { the encoder's: steps not handed over yet }
    mine: array of SizeInt;
    mineLen, sent: SizeInt;
    { the decoder's: its next step, and what it last saw of the above }
    next: SizeInt;
    seen: array of SizeInt;
    seenLen: SizeInt;
    whole: Boolean;
    procedure Send(const buf: TBytes; used: SizeInt; last: Boolean);
  end;

var
  { tests only (pas/tests/test_pipe.pas): the byte of the stream handed
    over with a bit flipped; or the step at which the encoder fails.
    -1: none }
  PipeFlip: SizeInt = -1;
  PipeFail: SizeInt = -1;

implementation

constructor TCodedPipe.Create;
begin
  inherited Create;
  InitCriticalSection(lock);
  more := RTLEventCreate;
end;

destructor TCodedPipe.Destroy;
begin
  if more <> nil then begin
    RTLEventDestroy(more);
    DoneCriticalSection(lock);
  end;
  inherited Destroy;
end;

procedure TCodedPipe.Send(const buf: TBytes; used: SizeInt; last: Boolean);
begin
  EnterCriticalSection(lock);
  try
    if used > Length(data) then SetLength(data, used + used div 2 + 4096);
    if used > sent then Move(buf[sent], data[sent], used - sent);
    if (PipeFlip >= sent) and (PipeFlip < used) then data[PipeFlip] := data[PipeFlip] xor 16;
    dataLen := used;
    if endsLen + mineLen > Length(ends) then SetLength(ends, 2 * (endsLen + mineLen));
    if mineLen > 0 then Move(mine[0], ends[endsLen], mineLen * SizeOf(SizeInt));
    Inc(endsLen, mineLen);
    if last then closed := True;
  finally
    LeaveCriticalSection(lock);
  end;
  sent := used;
  mineLen := 0;
  RTLEventSetEvent(more);
end;

procedure TCodedPipe.Wrote(const buf: TBytes; used: SizeInt);
begin
  if PipeFail >= 0 then begin
    if PipeFail = 0 then raise Exception.Create('test: the encoder fails');
    Dec(PipeFail);
  end;
  if mineLen >= Length(mine) then SetLength(mine, 2 * mineLen + 64);
  mine[mineLen] := used;
  Inc(mineLen);
  if used - sent >= 1024 + used div 16 then Send(buf, used, False);
end;

procedure TCodedPipe.Close(const body: TBytes);
begin
  Send(body, Length(body), True);
end;

procedure TCodedPipe.Stop;
begin
  EnterCriticalSection(lock);
  stopped := True;
  LeaveCriticalSection(lock);
  RTLEventSetEvent(more);
end;

procedure TCodedPipe.Need(var buf: TBytes);
var
  have: SizeInt;
  quit: Boolean;
begin
  { step `next` ends where the one after it starts }
  repeat
    if whole then Break;
    if (next + 1 < seenLen) and (seen[next + 1] + 8 <= Length(buf)) then Break;
    have := Length(buf);
    EnterCriticalSection(lock);
    try
      quit := stopped;
      if dataLen > have then begin
        SetLength(buf, dataLen);
        Move(data[have], buf[have], dataLen - have);
      end;
      if endsLen > seenLen then begin
        if endsLen > Length(seen) then SetLength(seen, 2 * endsLen);
        Move(ends[seenLen], seen[seenLen], (endsLen - seenLen) * SizeOf(SizeInt));
        seenLen := endsLen;
      end;
      whole := closed;
    finally
      LeaveCriticalSection(lock);
    end;
    if quit then raise EPipeStopped.Create('the encoder stopped');
    { the event stays set if it was set since; the limit is a safeguard }
    if not whole and (Length(buf) = have) then RTLEventWaitFor(more, 100);
  until False;
  Inc(next);
end;

procedure TCodedPipe.Rest(var buf: TBytes);
begin
  { past every step: until the stream is complete }
  next := High(SizeInt) - 1;
  Need(buf);
end;

end.
