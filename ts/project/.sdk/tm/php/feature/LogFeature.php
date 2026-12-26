<?php
declare(strict_types=1);

// ProjectName SDK log feature

require_once __DIR__ . '/BaseFeature.php';

class ProjectNameLogFeature extends ProjectNameBaseFeature
{
    private const LEVELS = ['trace' => 10, 'debug' => 20, 'info' => 30, 'warn' => 40,
        'error' => 50, 'fatal' => 60, 'silent' => 70];

    private mixed $client;
    private ?array $options;
    private mixed $logger;
    private int $floor;

    public function __construct()
    {
        parent::__construct();
        $this->version = '0.0.1';
        $this->name = 'log';
        $this->active = true;
        $this->client = null;
        $this->options = null;
        $this->logger = null;
        $this->floor = 0;
    }

    public function init(ProjectNameContext $ctx, array $options): void
    {
        $this->client = $ctx->client;
        $this->options = $options;
        $this->active = ($options['active'] ?? null) === true;

        if ($this->active) {
            if (isset($options['logger'])) {
                $this->logger = $options['logger'];
            } else {
                $this->logger = STDERR;
                // The built-in logger's alone: a caller's own filters for
                // itself. An unknown name is read as info.
                $this->floor = self::LEVELS[$options['level'] ?? 'info'] ?? self::LEVELS['info'];
            }
        }
    }

    // A log line leaves the pipeline, so it is cleaned before the logger
    // sees it.
    private function _loghook(string $hook, ProjectNameContext $ctx, string $level = 'info'): void
    {
        if (!$this->logger || (self::LEVELS[$level] ?? $this->floor) < $this->floor) {
            return;
        }
        $opname = $ctx->op ? $ctx->op->name : '';
        $msg = "hook={$hook} op={$opname}";
        $line = ($ctx->utility->clean)($ctx, "[" . strtoupper($level) . "] {$msg}");
        if (is_resource($this->logger)) {
            fwrite($this->logger, $line . "\n");
        } elseif (is_callable($this->logger)) {
            ($this->logger)($line);
        }
    }

    public function PostConstruct(ProjectNameContext $ctx): void { $this->_loghook('PostConstruct', $ctx); }
    public function PostConstructEntity(ProjectNameContext $ctx): void { $this->_loghook('PostConstructEntity', $ctx); }
    public function SetData(ProjectNameContext $ctx): void { $this->_loghook('SetData', $ctx); }
    public function GetData(ProjectNameContext $ctx): void { $this->_loghook('GetData', $ctx); }
    public function SetMatch(ProjectNameContext $ctx): void { $this->_loghook('SetMatch', $ctx); }
    public function GetMatch(ProjectNameContext $ctx): void { $this->_loghook('GetMatch', $ctx); }
    public function PrePoint(ProjectNameContext $ctx): void { $this->_loghook('PrePoint', $ctx); }
    public function PreSpec(ProjectNameContext $ctx): void { $this->_loghook('PreSpec', $ctx); }
    public function PreRequest(ProjectNameContext $ctx): void { $this->_loghook('PreRequest', $ctx); }
    public function PreResponse(ProjectNameContext $ctx): void { $this->_loghook('PreResponse', $ctx); }
    public function PreResult(ProjectNameContext $ctx): void { $this->_loghook('PreResult', $ctx); }
}
