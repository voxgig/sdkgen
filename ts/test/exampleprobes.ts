// The test-mode examples of the READMEs, run as printed: a program per language that holds each
// example, names it on a line of its own first, and prints the record after one that does not.

import { printedLines } from './mediaprobes'

// `example <i>`, then what that example prints.
const mark = (i: number) => 'example ' + i

// Which examples printed the record they loaded, whose parent is `planet_id: example...`.
function exampleRecords(out: string): boolean[] {
  return printedLines(out).join('\n').split(/^example \d+$/m).slice(1).map((part) => /planet_id\W.{0,24}?example/.test(part))
}

const joined = (examples: string[], write: (code: string, i: number) => string) =>
  examples.map(write).join('\n')

// The lines a program holds once, taken out of an example that repeats them.
const without = (code: string, line: RegExp) => code.split('\n').filter((l) => !line.test(l)).join('\n')


const node = (examples: string[]) => `
const { DemoSDK } = require('SDK_MODULE')

;(async () => {
${joined(examples, (code, i) => `console.log('${mark(i)}')
await (async () => {
${code}
})()`)}
})().catch((err) => {
  console.error(err)
  process.exit(1)
})
`


const py = (examples: string[]) => `
from demo_sdk import DemoSDK

${joined(examples, (code, i) => `print('${mark(i)}')
${code}
print(leaf.data_get())`)}
`


const go = (examples: string[]) => `package sdktest

import (
	"fmt"
	"testing"

	sdk "GOMODULE"
)

func TestExampleProbe(t *testing.T) {
${joined(examples, (code, i) => `	fmt.Println("${mark(i)}")
	func() {
${code}
	}()`)}
}
`


const rb = (examples: string[]) => `
require_relative 'Demo_sdk'

${joined(examples, (code, i) => `puts '${mark(i)}'
${code}
puts leaf.data_get`)}
`


const php = (examples: string[]) => `<?php
require_once __DIR__ . '/demo_sdk.php';

${joined(examples, (code, i) => `echo "${mark(i)}\\n";
${code}
print_r($leaf->data_get());`)}
`


const perl = (examples: string[]) => `
use strict;
use warnings;
use lib 'lib';
use DemoSDK;

${joined(examples, (code, i) => `print "${mark(i)}\\n";
{
${code}
print 'planet_id ', $leaf->data_get->{planet_id}, "\\n";
}`)}
`


const lua = (examples: string[]) => `
local sdk = require("demo_sdk")

${joined(examples, (code, i) => `print("${mark(i)}")
do
${code}
print("planet_id " .. tostring(result:data_get().planet_id))
end`)}
`


const java = (examples: string[]) => `
import java.util.*;
import voxgig.demosdk.core.*;

public class ExampleProbe {
${joined(examples, (code, i) => `  static void example${i}() {
${code}
  }
`)}
  public static void main(String[] args) {
${joined(examples, (_code, i) => `    System.out.println("${mark(i)}");
    example${i}();`)}
  }
}
`


const kotlin = (examples: string[]) => `package voxgig.demosdk.sdktest

import org.junit.jupiter.api.Test

import voxgig.demosdk.core.DemoSDK
import voxgig.demosdk.core.SdkEntity

class ExampleProbe {
${joined(examples, (code, i) => `  private fun example${i}() {
${code}
  }
`)}
  @Test
  fun exampleProbe() {
${joined(examples, (_code, i) => `    println("${mark(i)}")
    example${i}()`)}
  }
}
`


const scala = (examples: string[]) => `
import voxgig.demosdk.core.DemoSDK
import voxgig.demosdk.core.SdkEntity

object ExampleProbeMain {
${joined(examples, (code, i) => `  private def example${i}(): Unit = {
${code}
  }
`)}
  def main(args: Array[String]): Unit = {
${joined(examples, (_code, i) => `    println("${mark(i)}")
    example${i}()`)}
  }
}
`


const csharp = (examples: string[]) => `
using DemoSdk;
using Voxgig.Struct;

public static class ExampleProbe
{
${joined(examples, (code, i) => `    static void Example${i}()
    {
${code}
    }
`)}
    public static void Main()
    {
${joined(examples, (_code, i) => `        Console.WriteLine("${mark(i)}");
        Example${i}();`)}
    }
}
`


// print() of a map names no field.
const swift = (examples: string[]) => `import Foundation
import XCTest
@testable import DemoSdk

final class ExampleProbeTest: XCTestCase {
${joined(examples, (code, i) => `  func example${i}() throws {
${code}
    print("planet_id " + (gp((leaf.asNative as! Entity).data(), "planet_id").asString ?? "none"))
  }
`)}
  func testExampleProbe() throws {
${joined(examples, (_code, i) => `    print("${mark(i)}")
    try example${i}()`)}
  }
}
`


const elixir = (examples: string[]) => `
defmodule Demo.ExampleProbeTest do
  use ExUnit.Case

  test "example probe" do
${joined(examples, (code, i) => `    IO.puts("${mark(i)}")
${code}`)}
  end
end
`


const clojure = (examples: string[]) => joined(examples, (code, i) => `
(println "${mark(i)}")
${code}
(println (str "planet_id " (vs/getprop ((:data-get leaf)) "planet_id")))
`)


const rust = (examples: string[]) => `
${joined(examples, (code, i) => `fn example_${i}() {
${code}
println!("{:?}", leaf.data(None));
}
`)}
#[test]
fn example_probe() {
${joined(examples, (_code, i) => `    println!("${mark(i)}");
    example_${i}();`)}
}
`


// The tests reach core/api.h by its bare name.
const c = (examples: string[]) => `
#include "api.h"
#include <stdio.h>

${joined(examples, (code, i) => `static int example_${i}(void) {
${without(code, /^#include /)}
if (NULL != err || NULL == result) {
  fprintf(stderr, "failed: %s\\n", err ? err->msg : "no result");
  return 1;
}
printf("%s\\n", voxgig_to_json(result->vt->data(result, NULL)));
return 0;
}
`)}
int main(void) {
${joined(examples, (_code, i) => `  printf("${mark(i)}\\n");
  if (0 != example_${i}()) return 1;`)}
  return 0;
}
`


const cpp = (examples: string[]) => `
#include <iostream>

#include "harness.hpp"

using namespace sdk;

${joined(examples, (code, i) => `static void example_${i}() {
${code}
}
`)}
int main() {
${joined(examples, (_code, i) => `  std::cout << "${mark(i)}" << std::endl;
  example_${i}();`)}
  return 0;
}
`


const ZIG_TOP = /^const (std|sdk|h) = /

const zig = (examples: string[]) => `
const std = @import("std");
const sdk = @import("sdk");
const h = sdk.h;

${joined(examples, (code, i) => `fn example${i}() void {
${without(code, ZIG_TOP)}
}
`)}
test "example probe" {
${joined(examples, (_code, i) => `    std.debug.print("${mark(i)}\\n", .{});
    example${i}();`)}
}
`


const ocaml = (examples: string[]) => `
open Voxgig_struct
open Sdk_types
open Sdk_helpers

${joined(examples, (code, i) => `let () = print_endline "${mark(i)}"
${code}
`)}`


const PROGRAMS: Record<string, (examples: string[]) => string> = {
  node, py, go, rb, php, perl, lua, java, kotlin, scala, csharp, swift, elixir, clojure, rust, c, cpp, zig, ocaml,
}

// The program of each language, holding one target's examples.
function exampleProbes(examples: string[]): Record<string, string> {
  return Object.fromEntries(Object.entries(PROGRAMS).map(([name, program]) => [name, program(examples)]))
}


export {
  exampleProbes,
  exampleRecords,
}
