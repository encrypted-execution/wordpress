<?php
// Every default value of every internal function/method parameter, via
// Reflection (compiled from arginfo source strings at runtime by the engine).
// The full dump is hashed so the expectation stays small; failures are listed.
$dump = ''; $n = 0; $errors = [];
$fns = get_defined_functions()['internal'];
$refs = array_map(fn($f) => new ReflectionFunction($f), $fns);
foreach (get_declared_classes() as $c) {
    foreach ((new ReflectionClass($c))->getMethods() as $m) {
        if ($m->isInternal()) $refs[] = $m;
    }
}
foreach ($refs as $r) {
    $name = ($r instanceof ReflectionMethod ? $r->class . '::' : '') . $r->getName();
    foreach ($r->getParameters() as $p) {
        if (!$p->isDefaultValueAvailable()) continue;
        try {
            $v = $p->getDefaultValue();
            $c = $p->isDefaultValueConstant() ? $p->getDefaultValueConstantName() : '';
            $dump .= "$name \$" . $p->getName() . '=' . var_export($v, true) . " $c\n";
            $n++;
        } catch (Throwable $e) {
            $errors[] = "$name \$" . $p->getName() . ': ' . get_class($e) . ': ' . $e->getMessage();
        }
    }
}
echo "defaults: $n, md5: ", md5($dump), "\n";
echo implode("\n", $errors), "\n";
