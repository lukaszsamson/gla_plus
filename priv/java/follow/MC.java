import java.nio.file.Files;
import java.nio.file.Path;
import java.util.Arrays;
import java.util.List;

import tla2sany.semantic.OpDefNode;
import tlc2.TLC;
import tlc2.TLCGlobals;
import tlc2.tool.Action;
import tlc2.tool.ModelChecker;
import tlc2.tool.fp.FPSetConfiguration;
import tlc2.tool.impl.FastTool;
import tlc2.util.Context;
import tlc2.util.NoopStateWriter;
import tlc2.value.IValue;
import tlc2.value.impl.BoolValue;
import tlc2.value.impl.Value;
import util.SimpleFilenameToStream;

// Pinned TLC 1.7.4. One model, one worker, fresh checker per search.
// Keep the initialized Tool (SANY, definitions, constants and actions).
// The queue, fingerprint set, trace and counters belong to a new checker.
final class FollowUp {
    public static void main(String[] args) {
        try {
            run(args);
            System.exit(0);
        } catch (Exception e) {
            e.printStackTrace();
            System.exit(1);
        }
    }

    private static void run(String[] args) throws Exception {
        TLC tlc = new TLC();
        if (!tlc.handleParameters(Arrays.copyOfRange(args, 1, args.length))) System.exit(1);
        tlc.setResolver(new SimpleFilenameToStream());
        tlc.process();

        Path tmp = Path.of(args[0]);
        for (int i = 2; ; i++) {
            Path request = tmp.resolve("follow" + i);
            while (!Files.exists(request)) Thread.sleep(5);
            List<String> lines = Files.readAllLines(request);
            long start = System.currentTimeMillis();
            FastTool tool = (FastTool) TLCGlobals.mainChecker.tool;
            boolean input = lines.get(0).equals("input");
            if (input) {
                if (tool.getInitStateSpec().size() != 1)
                    throw new IllegalStateException("expected a single Init");
                String name = "GlaInput" + i;
                OpDefNode op = tool.getSpecProcessor().getRootModule().getOpDef(name);
                Action init = new Action(op.getBody(), Context.Empty, op);
                tool.getInitStateSpec().setElementAt(init, 0);
                if (tool.getInitStateSpec().elementAt(0) != init)
                    throw new IllegalStateException("TLC did not install " + name);
                System.out.println("GLA input " + i);
            } else {
                select(tool, lines.subList(1, lines.size()));
            }
            Path meta = Files.createDirectory(tmp.resolve("states" + i));
            TLCGlobals.mainChecker = new ModelChecker(tool, meta.toString(), new NoopStateWriter(),
                    input || lines.get(0).equals("TRUE"), null, new FPSetConfiguration(), start);
            TLCGlobals.mainChecker.modelCheck();
            System.out.println("Finished in " + (System.currentTimeMillis() - start) + "ms");
            if (!input) return;
        }
    }

    private static void select(FastTool tool, List<String> names) {
        String[] selected = tool.getInvNames();
        Action[] actions = tool.getInvariants();
        List<String> original = Arrays.asList(selected.clone());
        Action[] checked = actions.clone();
        if (!names.get(0).equals("GlaNoHalt") || names.size() > selected.length)
            throw new IllegalArgumentException("incompatible invariants");

        // Worker reads these two arrays from SpecProcessor. Keep the config
        // order. Any unused slots just repeat the pure halt = <<>> guard.
        for (int i = 0; i < selected.length; i++) {
            selected[i] = names.get(i < names.size() ? i : 0);
            if (selected[i].equals("GlaCheck_one_outcome")) {
                OpDefNode op = tool.getSpecProcessor().getRootModule().getOpDef("GlaSharedWitness");
                actions[i] = new Action(op.getBody(), Context.Empty, op);
            } else {
                actions[i] = checked[original.indexOf(selected[i])];
            }
        }
        if (tool.getInvariants() != actions || tool.getInvNames() != selected)
            throw new IllegalStateException("TLC did not install the requested invariants");
    }
}

public final class MC {
    private static IValue first;

    // GlaSharedWitness is used only in the second BFS. The caller also
    // checks this first observation against the original before using its trace.
    public static Value GlaSameOutcome(Value obs) {
        if (first == null) {
            first = obs.deepCopy();
            System.out.println("<<\"GLA_FIRST\", " + first + ">>");
        }
        return obs.equals(first) ? BoolValue.ValTrue : BoolValue.ValFalse;
    }
}
