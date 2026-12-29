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
        Path request = tmp.resolve("ready");
        FastTool tool = (FastTool) TLCGlobals.mainChecker.tool;
        // The input number advances only on a primary search. A follow-up
        // belongs to the current input and has its own search directory.
        String[] names = tool.getInvNames().clone();
        Action[] actions = tool.getInvariants().clone();
        int current = 1;
        for (int i = 2; ; i++) {
            while (!Files.exists(request)) Thread.sleep(5);
            List<String> lines = Files.readAllLines(request);
            Files.delete(request);
            long start = System.currentTimeMillis();
            boolean input = lines.get(0).equals("input " + (current + 1));
            if (input) {
                current++;
                if (tool.getInitStateSpec().size() != 1)
                    throw new IllegalStateException("expected a single Init");
                String name = "GlaInput" + current;
                OpDefNode op = tool.getSpecProcessor().getRootModule().getOpDef(name);
                Action init = new Action(op.getBody(), Context.Empty, op);
                tool.getInitStateSpec().setElementAt(init, 0);
                if (tool.getInitStateSpec().elementAt(0) != init)
                    throw new IllegalStateException("TLC did not install " + name);
                System.out.println("GLA input " + current);
            } else {
                if (!lines.get(0).equals("follow " + current))
                    throw new IllegalStateException("follow-up for a different input");
                select(tool, lines.subList(2, lines.size()), names, actions);
            }
            Path meta = Files.createDirectory(tmp.resolve("states" + i));
            TLCGlobals.mainChecker = new ModelChecker(tool, meta.toString(), new NoopStateWriter(),
                    input || lines.get(1).equals("TRUE"), null, new FPSetConfiguration(), start);
            TLCGlobals.mainChecker.modelCheck();
            // The follow-up selects a subset of invariants for this BFS
            // only. Restore both arrays before acknowledging the request.
            if (!input) {
                System.arraycopy(names, 0, tool.getInvNames(), 0, names.length);
                System.arraycopy(actions, 0, tool.getInvariants(), 0, actions.length);
                MC.resetWitness();
            }
            System.out.println("Finished in " + (System.currentTimeMillis() - start) + "ms");
        }
    }

    private static void select(FastTool tool, List<String> names, String[] all, Action[] checked) {
        String[] selected = tool.getInvNames();
        Action[] actions = tool.getInvariants();
        List<String> original = Arrays.asList(all);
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

    static void resetWitness() {
        first = null;
    }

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
