import java.security.MessageDigest;
import java.util.HexFormat;
// Independent JVM transcription of the reviewed Android Float equation.
class LoudnessReference {
    public static void main(String[] args) throws Exception {
        byte[] output = new byte[65536*2];
        for (int sample=-32768;sample<=32767;sample++) {
            float normalized=sample/32768f;
            float lifted=.96f*1.8f*normalized/(1f+(1.8f-1f)*Math.abs(normalized));
            int value=Math.round(Math.min(.96f,Math.max(-.96f,lifted))*32767f);
            int i=(sample+32768)*2;output[i]=(byte)value;output[i+1]=(byte)(value>>8);
            if(sample==1000 || sample==-1000 || sample==32767 || sample==-32768) System.out.println(sample+":"+value);
        }
        System.out.println(HexFormat.of().formatHex(MessageDigest.getInstance("SHA-256").digest(output)));
    }
}
