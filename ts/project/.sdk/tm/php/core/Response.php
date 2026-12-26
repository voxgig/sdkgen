<?php
declare(strict_types=1);

// ProjectName SDK response

require_once __DIR__ . '/../utility/Media.php';

class ProjectNameResponse
{
    public int $status;
    public string $status_text;
    public mixed $headers;
    public mixed $json_func;
    public bool $json_only;
    public mixed $body;
    public mixed $err;
    // Set by a transport that could not read a non-blank body as JSON.
    public bool $unreadable;
    // A reader of the body, its headers readable before the first byte.
    public mixed $stream;

    public function __construct(array $resmap = [])
    {
        $s = \Voxgig\Struct\Struct::getprop($resmap, 'status');
        $this->status = is_numeric($s) ? (int)$s : -1;
        $st = \Voxgig\Struct\Struct::getprop($resmap, 'statusText');
        $this->status_text = is_string($st) ? $st : '';
        $h = \Voxgig\Struct\Struct::getprop($resmap, 'headers');
        $this->headers = ($h === '__UNDEFINED__') ? null : $h;
        $jf = \Voxgig\Struct\Struct::getprop($resmap, 'json');
        $this->json_func = is_callable($jf) ? $jf : null;
        $b = \Voxgig\Struct\Struct::getprop($resmap, 'body');
        $this->body = ($b === '__UNDEFINED__') ? null : $b;
        // An answer that names no body is read by its json alone, and stays an
        // HTTP failure where that throws.
        $this->json_only = null === $this->body && ProjectNameMedia::hasBody($resmap);
        if ($this->json_only && null !== $this->json_func && 400 <= $this->status) {
            $read = $this->json_func;
            $this->json_func = static function () use ($read): mixed {
                try {
                    return $read();
                } catch (\Throwable $_e) {
                    return null;
                }
            };
        }
        $e = \Voxgig\Struct\Struct::getprop($resmap, 'err');
        $this->err = ($e === '__UNDEFINED__') ? null : $e;
        $this->unreadable = true === \Voxgig\Struct\Struct::getprop($resmap, 'unreadable');
        $st = $resmap['stream'] ?? null;
        $this->stream = null !== $st ? $st : (is_resource($this->body) ? $this->body : null);
    }
}
